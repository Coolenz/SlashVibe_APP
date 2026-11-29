'use strict';
const { spawn } = require('node:child_process');
const path = require('node:path');

const PREFIX = '@@sv ';

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/** Polls `probe` until it returns a value or the deadline passes. */
async function until(probe, { timeoutMs = 5_000, intervalMs = 15, what = 'condition' } = {}) {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    const value = await probe();
    if (value !== undefined && value !== null && value !== false) return value;
    if (Date.now() >= deadline) throw new Error(`timed out after ${timeoutMs} ms waiting for ${what}`);
    await sleep(intervalMs);
  }
}

/**
 * Spawns the driver with the environment the app would inject. Only PATH and HOME are
 * inherited, so a stray SLASHVIBE_* variable in the test runner cannot leak in.
 *
 * The driver is the Node library by default. `SLASHVIBE_TEST_DRIVER` names another
 * executable that speaks the same line protocol, the compiled Swift one, so that the
 * same behavior tests run against both libraries.
 */
function startDriver(env) {
  const command = process.env.SLASHVIBE_TEST_DRIVER
    ? [process.env.SLASHVIBE_TEST_DRIVER]
    : [process.execPath, path.join(__dirname, 'driver.js')];
  const child = spawn(command[0], command.slice(1), {
    env: { PATH: process.env.PATH, HOME: process.env.HOME, ...env },
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  const state = { events: [], stdout: '', stderr: '', exit: null };
  let announceExit;
  const exited = new Promise((resolve) => { announceExit = resolve; });
  let buffered = '';

  child.stdout.on('data', (chunk) => {
    const text = chunk.toString();
    state.stdout += text;
    buffered += text;
    let newline = buffered.indexOf('\n');
    while (newline >= 0) {
      const line = buffered.slice(0, newline);
      buffered = buffered.slice(newline + 1);
      if (line.startsWith(PREFIX)) state.events.push(JSON.parse(line.slice(PREFIX.length)));
      newline = buffered.indexOf('\n');
    }
  });
  child.stderr.on('data', (chunk) => {
    state.stderr += chunk.toString();
  });
  child.on('exit', (code, signal) => {
    state.exit = { code, signal };
    announceExit(state.exit);
  });

  let nextId = 1;

  return {
    state,
    exited,
    /**
     * Sends one command and resolves once the driver has processed it. Commands and
     * socket frames arrive on different channels, so "the plugin has done this
     * before the host replies" is guaranteed only by waiting for the receipt.
     */
    send: async (command) => {
      const id = nextId;
      nextId += 1;
      const mark = state.events.length;
      await new Promise((resolve, reject) => {
        child.stdin.write(`${JSON.stringify({ id, ...command })}\n`, (error) => (error ? reject(error) : resolve()));
      });
      await until(
        () => state.events.slice(mark).find((event) => event.event === 'ack' && event.value === id),
        { what: `the driver to process ${command.cmd} ${command.path ?? command.name ?? ''}` });
    },
    /**
     * Position in the event log. Take a mark before the action that should cause an
     * event, then look at what came after it: events often arrive in one batch, so
     * "the next event" after an earlier wait would miss the rest of the batch.
     */
    mark: () => state.events.length,
    /** Waits for the first event with this name after `mark`. */
    after: (mark, name, timeoutMs = 5_000) => until(
      () => state.events.slice(mark).find((event) => event.event === name),
      { timeoutMs, what: `event "${name}"` }),
    /** True once an event with this name arrived after `mark`. Returns at once. */
    seen: (mark, name) => state.events.slice(mark).some((event) => event.event === name),
    /** Every event with this name that arrived after `mark`, so far. */
    events: (mark, name) => state.events.slice(mark).filter((event) => event.event === name),
    /** Waits until any event so far satisfies `predicate`. */
    find: (predicate, timeoutMs = 5_000, what = 'event') => until(
      () => state.events.find(predicate), { timeoutMs, what }),
    /** Delivers a POSIX signal the way the app escalates a stop. */
    signal: (name) => child.kill(name),
    async stop() {
      if (!state.exit) child.kill('SIGKILL');
      await exited;
    },
  };
}

/** The access point the app injects, pointing at `url` with `token`. */
function pluginEnv(url, token, extra = {}) {
  return {
    SLASHVIBE_PLUGIN_WS_URL: url,
    SLASHVIBE_PLUGIN_TOKEN: token,
    SLASHVIBE_PLUGIN_LANGUAGE: 'en',
    ...extra,
  };
}

/** The `op` of every text frame a connection received, in order. */
function ops(connection) {
  return connection.frames.filter((frame) => frame.kind === 'text').map((frame) => frame.json?.op);
}

/** Waits for a text frame with this op, sent after the connection had `after` frames. */
function waitForOp(connection, op, { timeoutMs = 5_000, after = 0 } = {}) {
  return until(
    () => connection.frames.slice(after).find((frame) => frame.kind === 'text' && frame.json?.op === op),
    { timeoutMs, what: `"${op}"` },
  );
}

module.exports = { startDriver, pluginEnv, ops, waitForOp, until, sleep };
