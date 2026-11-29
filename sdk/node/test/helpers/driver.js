'use strict';
const fs = require('node:fs');
const readline = require('node:readline');
const sv = require('../..');

// Runs the library in its own process, the way the app runs a plugin. A test or a
// conformance suite drives it over stdin and watches stdout:
//   stdin, one JSON object per line, each answered by an "ack" carrying its id:
//     { "id": 1, "cmd": "on",   "name": "<source>" }   forward an event each time it fires
//     { "id": 2, "cmd": "call", "path": "device.render", "args": [...] }
//     { "id": 3, "cmd": "get",  "path": "config.get", "args": ["key"] }
//                                                           read a property (or call it); answers "value"
//     { "id": 4, "cmd": "run", "activateDelayMs": 0, "deactivateDelayMs": 0, "activateThrows": false }
//   stdout, lines prefixed with "@@sv ": { "event": "<name>", "value": ... }
//     "ack"      the command with this id was processed; its value is the id
//     "value"    answer to "get": { path, value }
//     "activated" / "deactivated"   the extension's activate() / deactivate() ran
//     "<source>" an event the test asked for with "on"
// The "ack" matters: commands and socket frames travel on different channels, so it
// is the only way for a caller to know the plugin has done something before it
// replies on the socket. Plugin output and library logs are not prefixed.

const PREFIX = '@@sv ';

function report(event, value) {
  fs.writeSync(1, `${PREFIX}${JSON.stringify({ event, value })}\n`);
}

/** Event sources reachable through the public API. */
const SOURCES = {
  'device.visible': (api, emit) => {
    api.device.onVisible(() => emit(true));
    api.device.onHidden(() => emit(false));
  },
  'device.key': (api, emit) => api.device.onKey(emit),
  'device.keyEvent': (api, emit) => api.device.onKeyEvent(emit),
  'device.joystick': (api, emit) => api.device.onJoystick(emit),
  'device.select': (api, emit) => api.device.onSelect(emit),
  'device.denied': (api, emit) => api.device.onDenied(emit),
  'device.stopped': (api, emit) => api.device.onStopped(emit),
  'device.frameRejected': (api, emit) => api.device.onFrameRejected(emit),
  'mic.subscribed': (api, emit) => api.mic.onSubscribed(emit),
  'mic.frame': (api, emit) => api.mic.onFrame((pcm, format) => emit({ bytes: pcm.byteLength, format })),
  'mic.denied': (api, emit) => api.mic.onDenied(emit),
  'mic.stopped': (api, emit) => api.mic.onStopped(emit),
  'page.message': (api, emit) => api.page.onMessage(emit),
  // Reports what config.get returns at the moment of the notification, next to the change itself.
  'config.changed': (api, emit) => api.config.onChange((change) => emit({ change, valueNow: api.config.get(change.key) })),
  'language.changed': (api, emit) => api.env.onLanguageChange(emit),
  'host.error': (api, emit) => api.onHostError(emit),
  'link.message': (api, emit) => api.link.onMessage(emit),
};

/** Methods whose first argument is bytes; JSON carries it as an array of numbers. */
const BYTE_ARGUMENTS = new Set(['device.sendFrame', 'device.sendSpeaker']);

/** The context activate() received; `state.*` commands resolve against it. */
let context = null;

/** The object holding the member named by `path`, and the member's name. */
function resolve(path) {
  const parts = path.split('.');
  const root = parts[0] === 'state' ? context : sv;
  const object = parts.slice(0, -1).reduce((node, name) => node[name], root);
  return [object, parts.at(-1)];
}

const sleep = (ms) => new Promise((resolvePromise) => setTimeout(resolvePromise, ms));

function handle(command) {
  if (command.cmd === 'on') {
    const source = SOURCES[command.name];
    if (source) source(sv, (value) => report(command.name, value));
    else report('driverError', `unknown source "${command.name}"`);
  } else if (command.cmd === 'call') {
    const [object, method] = resolve(command.path);
    const args = command.args ?? [];
    if (BYTE_ARGUMENTS.has(command.path)) args[0] = Uint8Array.from(args[0]);
    object[method](...args);
  } else if (command.cmd === 'get') {
    const [object, property] = resolve(command.path);
    const member = object[property];
    const value = typeof member === 'function' ? member.apply(object, command.args ?? []) : member;
    report('value', { path: command.path, value: value instanceof Set ? [...value] : value });
  } else if (command.cmd === 'run') {
    sv.run({
      activate: async (pluginContext) => {
        context = pluginContext;
        await sleep(command.activateDelayMs ?? 0);
        if (command.activateThrows) throw new Error('activate failed on purpose');
        report('activated', null);
      },
      deactivate: async () => {
        await sleep(command.deactivateDelayMs ?? 0);
        report('deactivated', null);
      },
    });
  }
}

const lines = readline.createInterface({ input: process.stdin });
lines.on('line', (line) => {
  let command;
  try {
    command = JSON.parse(line);
  } catch {
    return;
  }
  try {
    handle(command);
  } catch (error) {
    report('driverError', String(error instanceof Error ? error.stack : error));
  }
  // Sent after the command ran, and in the same synchronous write order as whatever it reported.
  if (command.id !== undefined) report('ack', command.id);
});
