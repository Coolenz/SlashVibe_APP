'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { startWsServer } = require('./helpers/ws-server.js');
const {
  startDriver, pluginEnv, ops, waitForOp, until, sleep,
} = require('./helpers/driver-host.js');

// Behavior of the library as a plugin process, checked from the outside: what
// reaches the host on the socket, which public events fire, and how the process
// exits. The host side is a test double; Tests/.../PluginSDKConformanceTests runs
// the same driver against the app's real connection server.

/** True when the tests run against the compiled Swift driver (SLASHVIBE_TEST_DRIVER), not the Node library. */
const swiftDriver = Boolean(process.env.SLASHVIBE_TEST_DRIVER);

const TOKEN = 'token-for-tests';
const ALL_CAPABILITIES = ['display', 'input', 'mic', 'speaker', 'page', 'view'];
const PARAMETERS = {
  op: 'displayStarted', width: 480, height: 800, logicalWidth: 800, logicalHeight: 480,
  format: 'jpeg', maxFrameBytes: 524_288, fps: 30,
};
const TREE = { type: 'stack', children: [{ type: 'text', text: 'Hi', style: 'title' }] };
const MIC_FORMAT = { sampleRate: 16_000, channels: 1, encoding: 'linear16' };
/** The library's first retry delay and its first reconnect delay; the tests check that they are respected. */
const RETRY_MS = 2_000;
const RECONNECT_MS = 1_000;

const helloAck = (capabilities = ALL_CAPABILITIES) => ({ op: 'helloAck', protocolVersion: 1, capabilities });
const starts = (connection) => ops(connection).filter((op) => op === 'displayStart').length;
const views = (connection) => connection.frames.filter((frame) => frame.json?.op === 'displayView');
const binaryFrames = (connection) => connection.frames.filter((frame) => frame.kind === 'binary');

/** A temporary directory laid out the way the app lays one out: a config file and a data directory. */
function pluginFiles(t, config) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'sv-sdk-test-'));
  const configFile = path.join(directory, 'config.json');
  const dataPath = path.join(directory, 'data');
  fs.writeFileSync(configFile, `${config}\n`);
  fs.mkdirSync(dataPath);
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  return { configFile, dataPath, env: { SLASHVIBE_PLUGIN_CONFIG: configFile, SLASHVIBE_PLUGIN_DATA: dataPath } };
}

/** Starts the host double and the driver, waits for `hello`, and acknowledges unless told not to. */
async function boot(t, {
  capabilities = ALL_CAPABILITIES, acknowledge = true, activateDelayMs = 0, deactivateDelayMs = 0,
  activateThrows = false, config = '{}',
} = {}) {
  const server = await startWsServer();
  const files = pluginFiles(t, config);
  const env = pluginEnv(server.url, TOKEN, files.env);
  const driver = startDriver(env);
  t.after(async () => {
    await driver.stop();
    await server.close();
  });
  await driver.send({ cmd: 'run', activateDelayMs, deactivateDelayMs, activateThrows });
  const connection = await until(() => server.connections[0], { what: 'the first connection' });
  await waitForOp(connection, 'hello');
  if (acknowledge) {
    server.send(helloAck(capabilities));
    await waitForOp(connection, 'ready');
  }
  return { server, driver, connection, ...files, env };
}

/** The driver's answer to a `get`: `{ path, value }`. */
async function read(driver, path, args) {
  const mark = driver.mark();
  await driver.send({ cmd: 'get', path, args });
  return (await driver.after(mark, 'value')).value;
}

const exitedWith = (driver, timeoutMs) => Promise.race([driver.exited, sleep(timeoutMs).then(() => null)]);

// ---- Handshake and readiness ----

test('hello is the first frame and nothing else is sent before helloAck', async (t) => {
  const { connection } = await boot(t, { acknowledge: false, activateDelayMs: 300 });
  assert.deepEqual(connection.frames[0].json, { op: 'hello', protocolVersion: 1, token: TOKEN });
  // activate() has long returned by now; ready still waits for helloAck.
  await sleep(700);
  assert.deepEqual(ops(connection), ['hello']);
});

test('ready follows helloAck promptly once activate() has returned', async (t) => {
  const { server, connection } = await boot(t, { acknowledge: false, activateDelayMs: 200 });
  await sleep(350);
  const ackAt = Date.now();
  server.send(helloAck());
  const ready = await waitForOp(connection, 'ready', { timeoutMs: 1_500 });
  assert.ok(ready.at - ackAt < 400, `ready came ${ready.at - ackAt} ms after helloAck`);
  assert.deepEqual(ops(connection), ['hello', 'ready']);
});

test('ready waits for activate() to return', async (t) => {
  const { server, driver, connection } = await boot(t, { acknowledge: false, activateDelayMs: 500 });
  const ackAt = Date.now();
  server.send(helloAck());
  const ready = await waitForOp(connection, 'ready', { timeoutMs: 3_000 });
  assert.ok(ready.at - ackAt >= 400, `ready came only ${ready.at - ackAt} ms after helloAck`);
  assert.equal(driver.seen(0, 'activated'), true);
});

test('a failing activate() ends the process with the reason on stderr', async (t) => {
  // Swift has no throwing activate(): a failure there is a crash, which the app restarts with backoff.
  if (swiftDriver) return t.skip('not applicable to the Swift library');
  const { server, driver, connection } = await boot(t, {
    acknowledge: false, activateThrows: true, activateDelayMs: 300,
  });
  // The handshake can complete while activate() is still failing.
  server.send(helloAck());
  const exit = await exitedWith(driver, 3_000);
  assert.deepEqual(exit, { code: 1, signal: null });
  assert.match(driver.state.stderr, /activate\(\) failed; exiting: Error: activate failed on purpose/);
  assert.deepEqual(ops(connection), ['hello'], 'ready is never sent');
});

test('business messages produced before ready are queued and sent after it', async (t) => {
  const { server, driver, connection } = await boot(t, { acknowledge: false });
  await driver.send({ cmd: 'call', path: 'page.post', args: [{ hello: 'world' }] });
  await driver.send({ cmd: 'call', path: 'sidebar.setBadge', args: ['3'] });
  assert.deepEqual(ops(connection), ['hello']);
  server.send(helloAck());
  await waitForOp(connection, 'badge');
  assert.deepEqual(ops(connection), ['hello', 'ready', 'pagePost', 'badge']);
  assert.deepEqual(connection.frames[2].json, { op: 'pagePost', data: { hello: 'world' } });
  assert.deepEqual(connection.frames[3].json, { op: 'badge', text: '3' });
});

test('every ping is answered with pong', async (t) => {
  const { server, connection } = await boot(t);
  const before = connection.frames.length;
  for (let index = 0; index < 3; index += 1) server.send({ op: 'ping' });
  await until(
    () => connection.frames.slice(before).filter((frame) => frame.json?.op === 'pong').length === 3,
    { what: 'three pong frames' });
  assert.deepEqual(ops(connection).slice(before), ['pong', 'pong', 'pong']);
});

// ---- Display session ----

test('nothing is requested from a host that advertises no capabilities', async (t) => {
  const { driver, connection } = await boot(t, { capabilities: [] });
  await driver.send({ cmd: 'call', path: 'device.render', args: [TREE] });
  await driver.send({ cmd: 'call', path: 'mic.subscribe', args: ['deviceMic'] });
  await driver.send({ cmd: 'call', path: 'device.sendFrame', args: [[0xff, 0xd8, 0xff, 0xd9]] });
  await driver.send({ cmd: 'call', path: 'device.sendSpeaker', args: [[1, 2, 3, 4]] });
  await sleep(300);
  assert.deepEqual(ops(connection), ['hello', 'ready']);
  assert.equal(binaryFrames(connection).length, 0);
  assert.match(driver.state.stderr, /does not offer the device display/);
  assert.match(driver.state.stderr, /does not offer a microphone/);
});

test('a component tree is sent only after displayStarted and is kept alive', async (t) => {
  const { server, driver, connection } = await boot(t);
  await driver.send({ cmd: 'on', name: 'device.visible' });
  await driver.send({ cmd: 'call', path: 'device.render', args: [TREE] });
  await waitForOp(connection, 'displayStart');
  await sleep(200);
  assert.deepEqual(ops(connection), ['hello', 'ready', 'displayStart'], 'no displayView before displayStarted');

  server.send(PARAMETERS);
  const first = await waitForOp(connection, 'displayView');
  assert.deepEqual(first.json, { op: 'displayView', tree: TREE });
  const second = await waitForOp(connection, 'displayView',
    { after: connection.frames.indexOf(first) + 1, timeoutMs: 3_000 });
  assert.ok(second.at - first.at >= 900, `keep-alive came after ${second.at - first.at} ms`);

  assert.deepEqual(driver.events(0, 'device.visible').map((event) => event.value), [true]);
  const { op, ...parameters } = PARAMETERS;
  assert.deepEqual(await read(driver, 'device.parameters'), { path: 'device.parameters', value: parameters });
  assert.equal(driver.state.stderr, '', 'nothing to warn about on the normal path');
});

test('a denial is retried with backoff, and displayAvailable retries at once', async (t) => {
  const { server, driver, connection } = await boot(t);
  await driver.send({ cmd: 'on', name: 'device.denied' });
  await driver.send({ cmd: 'call', path: 'device.render', args: [TREE] });
  const first = await waitForOp(connection, 'displayStart');

  let mark = driver.mark();
  server.send({ op: 'displayStartDenied', reason: 'busy' });
  assert.equal((await driver.after(mark, 'device.denied')).value, 'busy');
  const deniedAt = Date.now();
  const second = await waitForOp(connection, 'displayStart',
    { after: connection.frames.indexOf(first) + 1, timeoutMs: 6_000 });
  assert.ok(second.at - deniedAt >= RETRY_MS - 200, `the retry came after only ${second.at - deniedAt} ms`);

  mark = driver.mark();
  server.send({ op: 'displayStartDenied', reason: 'deviceUnavailable' });
  assert.equal((await driver.after(mark, 'device.denied')).value, 'deviceUnavailable');
  server.send({ op: 'displayAvailable' });
  const third = await waitForOp(connection, 'displayStart',
    { after: connection.frames.indexOf(second) + 1, timeoutMs: 1_500 });
  assert.ok(third.at - second.at < RETRY_MS, `displayAvailable did not bypass the backoff (${third.at - second.at} ms)`);
  server.send(PARAMETERS);
  await waitForOp(connection, 'displayView', { after: connection.frames.indexOf(third) });
});

test('displayStopped from the host ends the session, then the plugin asks again', async (t) => {
  const { server, driver, connection } = await boot(t);
  await driver.send({ cmd: 'on', name: 'device.visible' });
  await driver.send({ cmd: 'on', name: 'device.stopped' });
  await driver.send({ cmd: 'call', path: 'device.render', args: [TREE] });
  const first = await waitForOp(connection, 'displayStart');
  server.send(PARAMETERS);
  await waitForOp(connection, 'displayView');

  const mark = driver.mark();
  const stoppedAt = Date.now();
  server.send({ op: 'displayStopped', reason: 'deviceUnavailable' });
  assert.equal((await driver.after(mark, 'device.stopped')).value, 'deviceUnavailable');
  assert.equal((await driver.after(mark, 'device.visible')).value, false);
  await sleep(100);
  const treesAtStop = views(connection).length;
  await sleep(1_400);
  assert.equal(views(connection).length, treesAtStop, 'no trees after the session ended');
  assert.equal(starts(connection), 1, 'no tight-loop retry');
  const retry = await waitForOp(connection, 'displayStart',
    { after: connection.frames.indexOf(first) + 1, timeoutMs: 6_000 });
  assert.ok(retry.at - stoppedAt >= RETRY_MS - 200, `the retry came after only ${retry.at - stoppedAt} ms`);
});

test('switched away waits for displayAvailable instead of retrying into the busy gate', async (t) => {
  const { server, driver, connection } = await boot(t);
  await driver.send({ cmd: 'on', name: 'device.visible' });
  await driver.send({ cmd: 'on', name: 'device.stopped' });
  await driver.send({ cmd: 'call', path: 'device.render', args: [TREE] });
  const first = await waitForOp(connection, 'displayStart');
  server.send(PARAMETERS);
  await waitForOp(connection, 'displayView');

  const mark = driver.mark();
  server.send({ op: 'displayStopped', reason: 'switched' });
  assert.equal((await driver.after(mark, 'device.stopped')).value, 'switched');
  assert.equal((await driver.after(mark, 'device.visible')).value, false);
  const treesAtStop = views(connection).length;
  await sleep(RETRY_MS + 500);
  assert.equal(views(connection).length, treesAtStop, 'no retry while another source is selected');
  assert.equal(starts(connection), 1, 'retrying would only earn busy');

  // The user selects this plugin again: displayAvailable asks at once, past the backoff.
  const reselect = driver.mark();
  server.send({ op: 'displayAvailable' });
  await waitForOp(connection, 'displayStart',
    { after: connection.frames.indexOf(first) + 1, timeoutMs: 1_500 });
  assert.deepEqual(driver.events(reselect, 'device.stopped'), [], 'no stray stop on re-selection');
});

test('stop releases the screen at once: nothing follows it, and a late grant is handed back', async (t) => {
  const { server, driver, connection } = await boot(t);
  await driver.send({ cmd: 'on', name: 'device.visible' });
  await driver.send({ cmd: 'on', name: 'device.stopped' });
  await driver.send({ cmd: 'call', path: 'device.render', args: [TREE] });
  await waitForOp(connection, 'displayStart');
  server.send(PARAMETERS);
  await waitForOp(connection, 'displayView');

  const mark = driver.mark();
  await driver.send({ cmd: 'call', path: 'device.stop' });
  assert.deepEqual(driver.events(mark, 'device.visible').map((event) => event.value), [false],
    'hidden without waiting for the host');
  assert.deepEqual(await read(driver, 'device.parameters'), { path: 'device.parameters', value: null });
  await waitForOp(connection, 'displayStop');
  server.send({ op: 'displayStopped', reason: 'pluginRequested' });
  assert.equal((await driver.after(mark, 'device.stopped')).value, 'pluginRequested');
  assert.deepEqual(driver.events(mark, 'device.visible').map((event) => event.value), [false],
    'hidden is reported once');
  const treesAtStop = views(connection).length;
  await sleep(RETRY_MS + 500);
  assert.equal(views(connection).length, treesAtStop, 'keep-alive stopped');
  assert.equal(starts(connection), 1, 'no retry after pluginRequested');

  // The plugin asks again and changes its mind before the host answers.
  const before = connection.frames.length;
  await driver.send({ cmd: 'call', path: 'device.render', args: [TREE] });
  await waitForOp(connection, 'displayStart', { after: before });
  const late = driver.mark();
  await driver.send({ cmd: 'call', path: 'device.stop' });
  server.send(PARAMETERS);
  await waitForOp(connection, 'displayStop', { after: before });
  await sleep(200);
  assert.deepEqual(driver.events(late, 'device.visible'), [], 'a grant that arrives after stop() is never shown');
});

// ---- Binary frames ----

test('a pixel plugin asks for the screen with start(); frames flow only inside the session', async (t) => {
  const { server, driver, connection } = await boot(t);
  await driver.send({ cmd: 'on', name: 'device.visible' });
  const visible = driver.mark();
  await driver.send({ cmd: 'call', path: 'device.start', args: [15] });
  assert.deepEqual((await waitForOp(connection, 'displayStart')).json, { op: 'displayStart', fps: 15 });
  const jpeg = [[0xff, 0xd8, 0xff, 0xd9]];
  const pcm = [[1, 2, 3, 4]];
  await driver.send({ cmd: 'call', path: 'device.sendFrame', args: jpeg });
  await driver.send({ cmd: 'call', path: 'device.sendSpeaker', args: pcm });
  await sleep(200);
  assert.equal(binaryFrames(connection).length, 0, 'nothing before the session is active');

  server.send({ ...PARAMETERS, maxFrameBytes: 1_000, fps: 15 });
  assert.equal((await driver.after(visible, 'device.visible')).value, true);
  assert.equal((await read(driver, 'device.parameters')).value.fps, 15, 'the granted frame rate');
  await driver.send({ cmd: 'call', path: 'device.sendFrame', args: jpeg });
  await driver.send({ cmd: 'call', path: 'device.sendSpeaker', args: pcm });
  await until(() => binaryFrames(connection).length === 2, { what: 'two binary frames' });
  const [frame, speaker] = binaryFrames(connection);
  assert.deepEqual([...frame.bytes], [0x01, 0xff, 0xd8, 0xff, 0xd9]);
  assert.deepEqual([...speaker.bytes], [0x03, 1, 2, 3, 4]);
  await sleep(1_300);
  assert.equal(views(connection).length, 0, 'a pixel plugin sends its own frames: the library adds nothing');

  await driver.send({ cmd: 'call', path: 'device.sendFrame', args: [new Array(1_001).fill(0)] });
  await sleep(200);
  assert.equal(binaryFrames(connection).length, 2, 'an oversized frame is dropped locally');
  assert.match(driver.state.stderr, /frame dropped: 1001 bytes is over the 1000-byte limit/);

  const mark = driver.mark();
  server.send({ op: 'displayStopped', reason: 'deviceUnavailable' });
  assert.equal((await driver.after(mark, 'device.visible')).value, false);
  await driver.send({ cmd: 'call', path: 'device.sendFrame', args: jpeg });
  await driver.send({ cmd: 'call', path: 'device.sendSpeaker', args: pcm });
  await sleep(200);
  assert.equal(binaryFrames(connection).length, 2, 'nothing after the session ended');
});

// ---- Microphone ----

test('microphone: a denial is retried, frames arrive once subscribed, a stop resubscribes', async (t) => {
  const { server, driver, connection } = await boot(t);
  for (const name of ['mic.denied', 'mic.subscribed', 'mic.frame', 'mic.stopped']) {
    await driver.send({ cmd: 'on', name });
  }
  await driver.send({ cmd: 'call', path: 'mic.subscribe', args: ['deviceMic'] });
  const first = await waitForOp(connection, 'micSubscribe');
  assert.equal(first.json.source, 'deviceMic');
  const after = (frame) => ({ after: connection.frames.indexOf(frame) + 1 });

  let mark = driver.mark();
  const deniedAt = Date.now();
  server.send({ op: 'micSubscribeDenied', reason: 'permissionDenied' });
  assert.equal((await driver.after(mark, 'mic.denied')).value, 'permissionDenied');
  const second = await waitForOp(connection, 'micSubscribe', { ...after(first), timeoutMs: 6_000 });
  assert.ok(second.at - deniedAt >= RETRY_MS - 200, `the retry came after only ${second.at - deniedAt} ms`);

  mark = driver.mark();
  server.send({ op: 'micSubscribed', ...MIC_FORMAT, source: 'deviceMic' });
  assert.deepEqual((await driver.after(mark, 'mic.subscribed')).value, MIC_FORMAT);
  assert.deepEqual(await read(driver, 'mic.origin'), { path: 'mic.origin', value: 'deviceMic' });

  mark = driver.mark();
  server.sendBinary(Buffer.alloc(641, 0x02));
  assert.deepEqual((await driver.after(mark, 'mic.frame')).value, { bytes: 640, format: MIC_FORMAT });
  server.sendBinary(Buffer.from([0x7f, 1, 2, 3]));
  await sleep(150);
  assert.equal(driver.events(mark, 'mic.frame').length, 1, 'an unknown binary op is ignored');

  const stoppedAt = Date.now();
  mark = driver.mark();
  server.send({ op: 'micStopped', reason: 'interrupted' });
  assert.equal((await driver.after(mark, 'mic.stopped')).value, 'interrupted');
  assert.deepEqual(await read(driver, 'mic.format'), { path: 'mic.format', value: null },
    'no format without a subscription');
  assert.deepEqual(await read(driver, 'mic.origin'), { path: 'mic.origin', value: null },
    'no source without a subscription');
  const third = await waitForOp(connection, 'micSubscribe', { ...after(second), timeoutMs: 6_000 });
  assert.ok(third.at - stoppedAt >= RETRY_MS - 200, `the resubscribe came after only ${third.at - stoppedAt} ms`);

  mark = driver.mark();
  server.send({ op: 'micSubscribed', ...MIC_FORMAT, source: 'deviceMic' });
  assert.deepEqual((await driver.after(mark, 'mic.subscribed')).value, MIC_FORMAT, 'the plugin hears that it is back');
  await driver.send({ cmd: 'call', path: 'mic.unsubscribe' });
  await waitForOp(connection, 'micUnsubscribe');
  await sleep(300);
  assert.equal(ops(connection).at(-1), 'micUnsubscribe', 'nothing follows the unsubscribe');
});

test('microphone: subscribing to the other source switches the one subscription', async (t) => {
  const { server, driver, connection } = await boot(t);
  for (const name of ['mic.subscribed', 'mic.frame']) {
    await driver.send({ cmd: 'on', name });
  }
  await driver.send({ cmd: 'call', path: 'mic.subscribe', args: ['deviceMic'] });
  const first = await waitForOp(connection, 'micSubscribe');
  server.send({ op: 'micSubscribed', ...MIC_FORMAT, source: 'deviceMic' });
  await driver.after(driver.mark(), 'mic.subscribed');
  assert.deepEqual(await read(driver, 'mic.origin'), { path: 'mic.origin', value: 'deviceMic' });

  await driver.send({ cmd: 'call', path: 'mic.subscribe', args: ['systemMic'] });
  const second = await waitForOp(connection, 'micSubscribe', { after: connection.frames.indexOf(first) + 1 });
  assert.equal(second.json.source, 'systemMic');
  assert.deepEqual(await read(driver, 'mic.origin'), { path: 'mic.origin', value: 'deviceMic' },
    'the old source until the host confirms the switch');

  const mark = driver.mark();
  server.send({ op: 'micSubscribed', ...MIC_FORMAT, source: 'systemMic' });
  assert.deepEqual((await driver.after(mark, 'mic.subscribed')).value, MIC_FORMAT);
  assert.deepEqual(await read(driver, 'mic.origin'), { path: 'mic.origin', value: 'systemMic' });
  assert.deepEqual(ops(connection).filter((op) => op === 'micUnsubscribe'), [],
    'one subscribe moves the subscription; no unsubscribe in between');
});

test('microphone: a switch asked for while a request is in flight wins over the stale confirmation', async (t) => {
  const { server, driver, connection } = await boot(t);
  await driver.send({ cmd: 'on', name: 'mic.subscribed' });
  let before = connection.frames.length;
  await driver.send({ cmd: 'call', path: 'mic.subscribe', args: ['deviceMic'] });
  await waitForOp(connection, 'micSubscribe', { after: before });
  before = connection.frames.length;
  await driver.send({ cmd: 'call', path: 'mic.subscribe', args: ['systemMic'] });
  await waitForOp(connection, 'micSubscribe', { after: before });

  const mark = driver.mark();
  const confirmedAt = connection.frames.length;
  server.send({ op: 'micSubscribed', ...MIC_FORMAT, source: 'deviceMic' });
  const again = await waitForOp(connection, 'micSubscribe', { after: confirmedAt });
  assert.equal(again.json.source, 'systemMic', 'the stale confirmation asks again for the current source');
  await sleep(200);
  assert.deepEqual(driver.events(mark, 'mic.subscribed'), [], 'a source the plugin moved away from is never announced');

  server.send({ op: 'micSubscribed', ...MIC_FORMAT, source: 'systemMic' });
  assert.deepEqual((await driver.after(mark, 'mic.subscribed')).value, MIC_FORMAT);
});

test('unsubscribe while the request is in flight gives the subscription back once the host grants it', async (t) => {
  const { server, driver, connection } = await boot(t);
  await driver.send({ cmd: 'on', name: 'mic.subscribed' });
  await driver.send({ cmd: 'call', path: 'mic.subscribe', args: ['deviceMic'] });
  await waitForOp(connection, 'micSubscribe');
  await driver.send({ cmd: 'call', path: 'mic.unsubscribe' });

  const mark = driver.mark();
  server.send({ op: 'micSubscribed', ...MIC_FORMAT, source: 'deviceMic' });
  await waitForOp(connection, 'micUnsubscribe');
  await sleep(200);
  assert.deepEqual(driver.events(mark, 'mic.subscribed'), [], 'a subscription the plugin cancelled is never announced');
  assert.deepEqual(ops(connection), ['hello', 'ready', 'micSubscribe', 'micUnsubscribe']);
});

test('micUnsubscribe is not sent when there is no subscription', async (t) => {
  const { driver, connection } = await boot(t);
  await driver.send({ cmd: 'call', path: 'mic.unsubscribe' });
  await sleep(200);
  assert.deepEqual(ops(connection), ['hello', 'ready']);
});

// ---- Input ----

test('key presses arrive as events, and as a click on release', async (t) => {
  const { server, driver } = await boot(t);
  await driver.send({ cmd: 'on', name: 'device.keyEvent' });
  await driver.send({ cmd: 'on', name: 'device.key' });
  const base = { key: 2, eventTimeMs: 60_311, generation: 3 };

  let mark = driver.mark();
  server.send({ op: 'keyState', pressed: true, ...base, sequence: 21 });
  assert.deepEqual((await driver.after(mark, 'device.keyEvent')).value, { pressed: true, ...base, sequence: 21 });
  await sleep(150);
  assert.deepEqual(driver.events(mark, 'device.key'), [], 'no click on press');

  mark = driver.mark();
  server.send({ op: 'keyState', pressed: false, ...base, sequence: 22 });
  assert.deepEqual((await driver.after(mark, 'device.keyEvent')).value, { pressed: false, ...base, sequence: 22 });
  assert.deepEqual((await driver.after(mark, 'device.key')).value, { key: 'KEY2', action: 'click' });
});

test('joystick up and down move the selection of the first list, and never become clicks', async (t) => {
  const { server, driver, connection } = await boot(t);
  for (const name of ['device.select', 'device.key', 'device.joystick']) {
    await driver.send({ cmd: 'on', name });
  }
  const list = { type: 'list', selected: 0, items: [{ title: 'One' }, { title: 'Two' }, { title: 'Three' }] };
  const joy = (fields, sequence) => server.send({ op: 'joystickState', eventTimeMs: sequence * 10, generation: 1, sequence, ...fields });
  const render = async (tree) => {
    const before = connection.frames.length;
    await driver.send({ cmd: 'call', path: 'device.render', args: [tree] });
    return waitForOp(connection, 'displayView', { after: before });
  };

  await driver.send({ cmd: 'call', path: 'device.render', args: [list] });
  await waitForOp(connection, 'displayStart');
  server.send(PARAMETERS);
  const first = await waitForOp(connection, 'displayView');

  // Up from the first row has nowhere to go: no event, and no click either.
  let mark = driver.mark();
  joy({ direction: 'up' }, 1);
  await sleep(150);
  assert.deepEqual(driver.events(mark, 'device.select'), []);
  assert.deepEqual(driver.events(mark, 'device.key'), []);

  mark = driver.mark();
  joy({ direction: 'center' }, 2);
  joy({ direction: 'down' }, 3);
  assert.equal((await driver.after(mark, 'device.select')).value, 1);
  const second = await waitForOp(connection, 'displayView', { after: connection.frames.indexOf(first) + 1 });
  assert.equal(second.json.tree.selected, 1);
  // The plugin's tree still says 0: what the joystick moved to must survive the resend.
  const kept = await waitForOp(connection, 'displayView', { after: connection.frames.indexOf(second) + 1, timeoutMs: 3_000 });
  assert.equal(kept.json.tree.selected, 1, 'the keep-alive did not keep the moved row');
  assert.deepEqual(kept.json.tree.items, list.items, 'the rest of the tree is sent as the plugin wrote it');

  mark = driver.mark();
  joy({ direction: 'center' }, 4);
  joy({ direction: 'left' }, 5);
  assert.deepEqual((await driver.after(mark, 'device.key')).value, { key: 'LEFT', action: 'click' });

  mark = driver.mark();
  joy({ reset: true }, 7);
  assert.deepEqual((await driver.after(mark, 'device.joystick')).value,
    { reset: true, sequence: 7, eventTimeMs: 70, generation: 1 });

  // A tree with another `selected` is the plugin moving the selection itself.
  const own = await render({ ...list, selected: 2 });
  assert.equal(own.json.tree.selected, 2);
  mark = driver.mark();
  joy({ direction: 'center' }, 8);
  joy({ direction: 'up' }, 9);
  assert.equal((await driver.after(mark, 'device.select')).value, 1);
});

// ---- Disconnects ----

test('an unexpected disconnect reconnects with backoff and asks for the display again', async (t) => {
  const { server, driver, connection } = await boot(t);
  await driver.send({ cmd: 'on', name: 'device.visible' });
  await driver.send({ cmd: 'call', path: 'device.render', args: [TREE] });
  await waitForOp(connection, 'displayStart');
  server.send(PARAMETERS);
  await waitForOp(connection, 'displayView');

  const mark = driver.mark();
  const droppedAt = Date.now();
  server.drop();
  assert.equal((await driver.after(mark, 'device.visible')).value, false, 'the session is gone');
  const second = await until(() => server.connections[1], { timeoutMs: 6_000, what: 'the second connection' });
  assert.ok(Date.now() - droppedAt >= RECONNECT_MS - 150, `the reconnect came after only ${Date.now() - droppedAt} ms`);
  await waitForOp(second, 'hello');
  assert.deepEqual(second.frames[0].json, { op: 'hello', protocolVersion: 1, token: TOKEN }, 'the same token is reused');

  // A connection that dies before it is ready doubles the delay.
  const droppedAgainAt = Date.now();
  server.drop();
  const third = await until(() => server.connections[2], { timeoutMs: 6_000, what: 'the third connection' });
  assert.ok(Date.now() - droppedAgainAt >= 2 * RECONNECT_MS - 150,
    `the second reconnect came after only ${Date.now() - droppedAgainAt} ms`);
  await waitForOp(third, 'hello');
  server.send(helloAck());
  await waitForOp(third, 'ready');
  await waitForOp(third, 'displayStart');
  assert.equal(driver.state.exit, null, 'the process is still running');
  assert.equal(driver.events(0, 'activated').length, 1, 'activate() does not run again');
});

test('a protocol violation is reported, then the client reconnects and is ready again', async (t) => {
  const { server, driver } = await boot(t);
  await driver.send({ cmd: 'on', name: 'host.error' });
  const mark = driver.mark();
  server.send({ op: 'error', code: 'invalidMessage', message: 'business message before ready' });
  server.drop();
  assert.deepEqual((await driver.after(mark, 'host.error')).value,
    { code: 'invalidMessage', message: 'business message before ready' });
  const second = await until(() => server.connections[1], { timeoutMs: 6_000, what: 'the second connection' });
  await waitForOp(second, 'hello');
  server.send(helloAck());
  await waitForOp(second, 'ready');
});

test('three protocol violations in a row end the process instead of looping', async (t) => {
  const { server, driver } = await boot(t);
  for (const index of [1, 2]) {
    server.send({ op: 'error', code: 'invalidMessage', message: `violation ${index}` });
    server.drop();
    const next = await until(() => server.connections[index], { timeoutMs: 8_000, what: `connection ${index + 1}` });
    await waitForOp(next, 'hello');
    server.send(helloAck());
    await waitForOp(next, 'ready');
  }
  server.send({ op: 'error', code: 'invalidMessage', message: 'violation 3' });
  server.drop();
  const exit = await exitedWith(driver, 4_000);
  assert.deepEqual(exit, { code: 1, signal: null });
  assert.match(driver.state.stderr, /protocol violations in a row/);
  assert.equal(server.connections.length, 3, 'no fourth connection');
});

test('an unauthorized token ends the process instead of reconnecting', async (t) => {
  const { server, driver } = await boot(t, { acknowledge: false });
  server.send({ op: 'error', code: 'unauthorized', message: 'token is not valid for this host run' });
  server.drop();
  const exit = await exitedWith(driver, 4_000);
  assert.deepEqual(exit, { code: 1, signal: null });
  assert.equal(server.connections.length, 1);
});

// ---- Stopping ----

test('shutdown runs deactivate and exits with status 0', async (t) => {
  const { server, driver } = await boot(t);
  const mark = driver.mark();
  server.send({ op: 'shutdown' });
  assert.equal((await driver.after(mark, 'deactivated')).value, null);
  assert.deepEqual(await exitedWith(driver, 2_000), { code: 0, signal: null });
});

test('shutdown waits for deactivate to finish', async (t) => {
  const { server, driver } = await boot(t, { deactivateDelayMs: 400 });
  const sentAt = Date.now();
  server.send({ op: 'shutdown' });
  assert.deepEqual(await exitedWith(driver, 3_000), { code: 0, signal: null });
  assert.ok(Date.now() - sentAt >= 350, `exited after only ${Date.now() - sentAt} ms`);
  assert.equal(driver.events(0, 'deactivated').length, 1);
});

test('SIGTERM runs deactivate and exits with status 0', async (t) => {
  const { driver } = await boot(t);
  const mark = driver.mark();
  driver.signal('SIGTERM');
  assert.equal((await driver.after(mark, 'deactivated')).value, null);
  assert.deepEqual(await exitedWith(driver, 2_000), { code: 0, signal: null });
});

// ---- Files, config and notifications ----

test('config values come from the file, and listeners see new values as they are told about them', async (t) => {
  const { driver, configFile } = await boot(t, { config: '{"greeting":"hello","count":2}' });
  await driver.send({ cmd: 'on', name: 'config.changed' });
  assert.deepEqual(await read(driver, 'config.get', ['greeting']), { path: 'config.get', value: 'hello' });
  assert.deepEqual(await read(driver, 'config.get', ['count']), { path: 'config.get', value: 2 });
  assert.equal('value' in await read(driver, 'config.get', ['missing']), false, 'an undeclared key has no value');

  // The app replaces the file atomically; do the same.
  const mark = driver.mark();
  const replacement = `${configFile}.tmp`;
  fs.writeFileSync(replacement, '{"greeting":"hi"}\n');
  fs.renameSync(replacement, configFile);
  await until(async () => (driver.events(mark, 'config.changed').length === 2 ? true : undefined),
    { timeoutMs: 3_000, what: 'the config change' });
  const changes = driver.events(mark, 'config.changed')
    .map((event) => event.value).sort((a, b) => a.change.key.localeCompare(b.change.key));
  // valueNow is what config.get returned inside the notification; it is absent for a removed key.
  assert.deepEqual(changes, [
    { change: { key: 'count' } },
    { change: { key: 'greeting', value: 'hi' }, valueNow: 'hi' },
  ]);
  assert.deepEqual(await read(driver, 'config.get', ['greeting']), { path: 'config.get', value: 'hi' });
});

test('state lives in the data directory and survives a process restart', async (t) => {
  const { server, driver, env, dataPath } = await boot(t);
  await driver.send({ cmd: 'call', path: 'state.set', args: ['counter', 7] });
  assert.deepEqual(await read(driver, 'state.get', ['counter']), { path: 'state.get', value: 7 });
  assert.equal('value' in await read(driver, 'state.get', ['missing']), false);
  assert.deepEqual(fs.readdirSync(dataPath), ['state.json'], 'one file, and no leftover temporary file');
  assert.equal(fs.statSync(path.join(dataPath, 'state.json')).mode & 0o777, 0o600);

  await driver.stop();
  const second = startDriver(env);
  t.after(() => second.stop());
  await second.send({ cmd: 'run' });
  const connection = await until(() => server.connections[1], { what: 'the second connection' });
  await waitForOp(connection, 'hello');
  server.send(helloAck());
  await waitForOp(connection, 'ready');
  assert.deepEqual(await read(second, 'state.get', ['counter']), { path: 'state.get', value: 7 });
});

test('notifications reach the plugin: page messages, language, rejected trees, unknown ops', async (t) => {
  const { server, driver } = await boot(t);
  for (const name of ['page.message', 'language.changed', 'device.frameRejected', 'link.message']) {
    await driver.send({ cmd: 'on', name });
  }
  assert.deepEqual(await read(driver, 'env.language'), { path: 'env.language', value: 'en' });

  const mark = driver.mark();
  server.send({ op: 'pageMessage', data: { type: 'add', title: 'Book flights' } });
  server.send({ op: 'languageChanged', language: 'zh-Hans' });
  server.send({ op: 'displayFrameRejected', reason: 'invalidView' });
  server.send({ op: 'teleport', x: 1 });
  assert.deepEqual((await driver.after(mark, 'page.message')).value, { type: 'add', title: 'Book flights' });
  assert.equal((await driver.after(mark, 'language.changed')).value, 'zh-Hans');
  assert.equal((await driver.after(mark, 'device.frameRejected')).value, 'invalidView');
  // A newer host may send ops this library does not know; they are not dropped.
  await until(async () => (driver.events(mark, 'link.message').length === 4 ? true : undefined),
    { what: 'four link messages' });
  assert.deepEqual(driver.events(mark, 'link.message').at(-1).value, { op: 'teleport', x: 1 });
  assert.deepEqual(await read(driver, 'env.language'), { path: 'env.language', value: 'zh-Hans' });
});

test('log writes to stdout, or to stderr for warn and error', async (t) => {
  const { driver } = await boot(t);
  await driver.send({ cmd: 'call', path: 'log', args: ['started', 'debug'] });
  await driver.send({ cmd: 'call', path: 'log', args: [{ answer: 42 }] });
  await driver.send({ cmd: 'call', path: 'log', args: ['careful', 'warn'] });
  await driver.send({ cmd: 'call', path: 'log', args: ['broken', 'error'] });
  await until(() => driver.state.stderr.includes('[error] broken'), { what: 'the error line' });
  assert.match(driver.state.stdout, /^\[debug\] started$/m);
  assert.match(driver.state.stdout, /^\[info\] {"answer":42}$/m);
  assert.deepEqual(driver.state.stderr, '[warn] careful\n[error] broken\n', 'nothing else reaches stderr');
});

test('a call with a missing payload is reported, not sent as a broken message', async (t) => {
  // The Swift API is typed: a call without its tree or data does not compile.
  if (swiftDriver) return t.skip('not applicable to the Swift library');
  const { driver, connection } = await boot(t);
  await driver.send({ cmd: 'call', path: 'page.post' });
  await driver.send({ cmd: 'call', path: 'device.render' });
  await driver.send({ cmd: 'call', path: 'device.start', args: [31] });
  assert.match(driver.state.stderr, /page\.post\(data\) was called without data/);
  assert.match(driver.state.stderr, /device\.render\(tree\) was called without a tree/);
  assert.match(driver.state.stderr, /device\.start\(31\) was ignored/);
  await sleep(200);
  assert.deepEqual(ops(connection), ['hello', 'ready']);
});

test('the library refuses to start outside the app', async (t) => {
  const driver = startDriver({});
  t.after(() => driver.stop());
  const exit = await exitedWith(driver, 3_000);
  assert.equal(exit?.code, 1);
  assert.match(driver.state.stderr, /must be started by the SlashVibe app/);
});
