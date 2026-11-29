import * as fs from 'node:fs';
import * as path from 'node:path';
import {
  BINARY_OPS,
  FPS_TIERS,
  PROTOCOL_VERSION,
  type DisplayParameters,
  type DisplayStartDeniedReason,
  type DisplayStoppedReason,
  type DisplayViewMessage,
  type FpsTier,
  type FrameRejectionReason,
  type HostMessage,
  type JoystickDirection,
  type JsonValue,
  type Language,
  type ListNode,
  type MicOrigin,
  type MicReason,
  type PluginToHostMessage,
  type ViewNode,
} from './protocol';
import type {
  ConfigChange,
  DeviceKeyClick,
  Extension,
  HostError,
  JoystickEvent,
  KeyEvent,
  LogLevel,
  MicFormat,
  PluginContext,
  PluginState,
  SlashVibe,
  Subscription,
} from './types';

// ---- Client policy: this library's choice, not protocol rules ----

/** Delay before the first `displayStart` retry after a denial, and its cap. */
const DISPLAY_RETRY_FIRST_MS = 2_000;
const DISPLAY_RETRY_MAX_MS = 30_000;
const MIC_RETRY_FIRST_MS = 2_000;
const MIC_RETRY_MAX_MS = 30_000;
/** Delay before the first reconnect after an unexpected disconnect, and its cap. */
const RECONNECT_FIRST_MS = 1_000;
const RECONNECT_MAX_MS = 30_000;
/** The device hides the picture 2 s after its last frame; resend the tree well before that. */
const VIEW_KEEPALIVE_MS = 1_000;
const CONFIG_POLL_INTERVAL_MS = 1_000;
/** Business messages queued before `ready`; the oldest are dropped beyond this. */
const OUTBOX_LIMIT = 256;
/** Time given to pending stdout/stderr writes before the process exits. */
const EXIT_FLUSH_MS = 200;
/** `deactivate()` gets this long before the process exits without it; the host sends SIGKILL at 5 s. */
const DEACTIVATE_BUDGET_MS = 4_000;
/**
 * A client that breaks the same protocol rule on every connection would flap
 * forever, because the reconnect delay resets on every `ready`. Exit instead:
 * the app then restarts the plugin with growing backoff and shows the restarts.
 */
const MAX_VIOLATIONS_IN_A_ROW = 3;

// ---- Access point ----

/** The app injects these when it launches the plugin; without the first two there is nothing to connect to. */
function requiredEnv(name: string): string {
  const value = process.env[name];
  if (!value) {
    throw new Error(`slashvibe: this plugin must be started by the SlashVibe app (${name} is not set)`);
  }
  return value;
}

const WS_URL = requiredEnv('SLASHVIBE_PLUGIN_WS_URL');
const TOKEN = requiredEnv('SLASHVIBE_PLUGIN_TOKEN');
const CONFIG_FILE = process.env.SLASHVIBE_PLUGIN_CONFIG ?? null;
const DATA_DIR = process.env.SLASHVIBE_PLUGIN_DATA ?? null;

/**
 * The part of the WebSocket API this library uses. Declared here because the
 * Node type declarations do not declare the global `WebSocket`, and enabling
 * the DOM library to get it conflicts with them.
 */
interface Socket {
  binaryType: string;
  send(data: string | Uint8Array): void;
  close(): void;
  addEventListener(type: 'open', listener: () => void): void;
  addEventListener(type: 'message', listener: (event: { data: string | ArrayBuffer }) => void): void;
  addEventListener(type: 'close' | 'error', listener: () => void): void;
}

// ---- Logging ----

function writeLine(fd: number, line: string): void {
  // A synchronous write cannot be truncated by process.exit(), unlike a write to a pipe.
  try {
    fs.writeSync(fd, `${line}\n`);
  } catch {
    // The app stopped reading the pipe. A failed log line must not take the plugin down.
  }
}

function describe(value: unknown): string {
  if (typeof value === 'string') return value;
  if (value instanceof Error) return value.stack || value.message;
  try {
    return JSON.stringify(value) ?? String(value);
  } catch {
    // A cyclic value has no JSON form; its type is still worth a line.
    return String(value);
  }
}

function report(what: string, error: unknown): void {
  writeLine(2, `[slashvibe] ${what}: ${describe(error)}`);
}

function log(message: unknown, level: LogLevel = 'info'): void {
  writeLine(level === 'error' || level === 'warn' ? 2 : 1, `[${level}] ${describe(message)}`);
}

const warned = new Set<string>();

function warnOnce(id: string, message: string): void {
  if (warned.has(id)) return;
  warned.add(id);
  log(message, 'warn');
}

// ---- Events ----

interface Events {
  ready: undefined;
  'device.visible': boolean;
  'device.key': DeviceKeyClick;
  'device.keyEvent': KeyEvent;
  'device.joystick': JoystickEvent;
  'device.select': number;
  'device.denied': DisplayStartDeniedReason;
  'device.stopped': DisplayStoppedReason;
  'device.frameRejected': FrameRejectionReason;
  'mic.frame': { pcm: Buffer; format: MicFormat };
  'mic.subscribed': MicFormat;
  'mic.denied': MicReason;
  'mic.stopped': MicReason;
  'page.message': JsonValue;
  'config.changed': ConfigChange;
  'language.changed': Language;
  'host.error': HostError;
  'link.message': HostMessage;
}

class Emitter {
  private readonly listeners = new Map<keyof Events, Set<(value: never) => void>>();

  on<K extends keyof Events>(event: K, listener: (value: Events[K]) => void): Subscription {
    const set = this.listeners.get(event) ?? new Set<(value: never) => void>();
    this.listeners.set(event, set);
    const cast = listener as (value: never) => void;
    set.add(cast);
    return { dispose: () => { set.delete(cast); } };
  }

  emit<K extends keyof Events>(event: K, value: Events[K]): void {
    for (const listener of this.listeners.get(event) ?? []) {
      try {
        (listener as (value: Events[K]) => void)(value);
      } catch (error) {
        // A throwing listener must not break the connection: the other listeners
        // and the protocol state machine still have to run.
        report(`listener for "${String(event)}" threw`, error);
      }
    }
  }
}

const events = new Emitter();

// ---- Config and state ----

function readObject(file: string, what: string, missingIsNormal: boolean): Record<string, JsonValue> {
  let text: string;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (error) {
    if (missingIsNormal && (error as NodeJS.ErrnoException).code === 'ENOENT') return {};
    report(`could not read the ${what} at ${file}`, error);
    return {};
  }
  try {
    const parsed: unknown = JSON.parse(text);
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
      throw new Error('the file does not contain a JSON object');
    }
    return parsed as Record<string, JsonValue>;
  } catch (error) {
    report(`could not read the ${what} at ${file}`, error);
    return {};
  }
}

let config = CONFIG_FILE ? readObject(CONFIG_FILE, 'config file', false) : {};

if (CONFIG_FILE) {
  // Polling the path, rather than watching the file, survives the app's atomic
  // replace of the config file: a watch on the file would keep looking at the
  // replaced inode.
  fs.watchFile(CONFIG_FILE, { interval: CONFIG_POLL_INTERVAL_MS }, () => {
    const previous = config;
    const next = readObject(CONFIG_FILE, 'config file', false);
    // Listeners read the new values while they are being told about the change.
    config = next;
    for (const key of new Set([...Object.keys(previous), ...Object.keys(next)])) {
      if (previous[key] !== next[key]) events.emit('config.changed', { key, value: next[key] });
    }
  });
}

const STATE_FILE = DATA_DIR ? path.join(DATA_DIR, 'state.json') : null;
let stateValues: Record<string, JsonValue> = STATE_FILE ? readObject(STATE_FILE, 'state file', true) : {};

const state: PluginState = {
  get: (key) => stateValues[key],
  set: (key, value) => {
    stateValues[key] = value as JsonValue;
    if (!STATE_FILE) return;
    // Write-then-rename: a crash in the middle of the write leaves the previous file intact.
    const temporary = `${STATE_FILE}.tmp`;
    fs.writeFileSync(temporary, JSON.stringify(stateValues), { mode: 0o600 });
    fs.renameSync(temporary, STATE_FILE);
  },
};

let language: Language = process.env.SLASHVIBE_PLUGIN_LANGUAGE === 'zh-Hans' ? 'zh-Hans' : 'en';

// ---- Connection state ----

type SocketConstructor = new (url: string) => Socket;

let extension: Extension | null = null;
let activation: Promise<void> = Promise.resolve();
let socket: Socket | null = null;
/** `helloAck` was received on the current connection. */
let connected = false;
let readySent = false;
let stopping: Promise<void> | null = null;
/** Set when reconnecting cannot help: only relaunching the plugin with a new token can. */
let givingUp = false;
let reconnectAttempt = 0;
let violationsInARow = 0;
let reconnectTimer: NodeJS.Timeout | null = null;
let capabilities = new Set<string>();
const outbox: PluginToHostMessage[] = [];

function clear(timer: NodeJS.Timeout | null): null {
  if (timer) clearTimeout(timer);
  return null;
}

function send(message: PluginToHostMessage): void {
  // After shutdown the app drops everything this plugin sends.
  if (stopping) return;
  if (readySent && socket) {
    socket.send(JSON.stringify(message));
    return;
  }
  if (outbox.length >= OUTBOX_LIMIT) {
    outbox.shift();
    warnOnce('outbox', `more than ${OUTBOX_LIMIT} messages are waiting for the connection; dropping the oldest`);
  }
  outbox.push(message);
}

function sendBinary(op: number, payload: Uint8Array): void {
  if (stopping || !readySent || !socket) return;
  const frame = new Uint8Array(1 + payload.byteLength);
  frame[0] = op;
  frame.set(payload, 1);
  socket.send(frame);
}

function connect(): void {
  connected = false;
  readySent = false;
  const current = new (globalThis as unknown as { WebSocket: SocketConstructor }).WebSocket(WS_URL);
  socket = current;
  current.binaryType = 'arraybuffer';
  current.addEventListener('open', () => {
    // hello is the first frame of every connection.
    current.send(JSON.stringify({ op: 'hello', protocolVersion: PROTOCOL_VERSION, token: TOKEN }));
  });
  current.addEventListener('message', (event) => {
    if (typeof event.data === 'string') onText(current, event.data);
    else if (event.data instanceof ArrayBuffer) onBinary(event.data);
  });
  current.addEventListener('error', () => {
    // The close event carries the outcome; nothing to do here.
  });
  current.addEventListener('close', () => {
    // A newer connection may already have replaced this one.
    if (socket === current) onClosed();
  });
}

type HelloAck = Extract<HostMessage, { op: 'helloAck' }>;

function onText(from: Socket, text: string): void {
  let message: HostMessage;
  try {
    message = JSON.parse(text) as HostMessage;
  } catch {
    return;
  }
  if (typeof message?.op !== 'string') return;
  events.emit('link.message', message);
  switch (message.op) {
    case 'helloAck': onHelloAck(from, message); break;
    case 'ping':
      // A ping means the host has considered this connection healthy for a whole interval.
      violationsInARow = 0;
      send({ op: 'pong' });
      break;
    case 'shutdown': void beginShutdown(); break;
    case 'error': onHostError(message); break;
    case 'displayAvailable': onDisplayAvailable(); break;
    case 'displayStarted': onDisplayStarted(message); break;
    case 'displayStartDenied': onDisplayDenied(message.reason); break;
    case 'displayStopped': onDisplayStopped(message.reason); break;
    case 'displayFrameRejected': onFrameRejected(message.reason); break;
    case 'joystickState': onJoystickState(message); break;
    case 'keyState': onKeyState(message); break;
    case 'micSubscribed': onMicSubscribed(message); break;
    case 'micSubscribeDenied': onMicEnded('mic.denied', message.reason); break;
    case 'micStopped': onMicEnded('mic.stopped', message.reason); break;
    case 'pageMessage': events.emit('page.message', message.data); break;
    case 'languageChanged': onLanguageChanged(message.language); break;
    default:
      // An unknown op comes from a newer host.
      break;
  }
}

function onHelloAck(from: Socket, message: HelloAck): void {
  if (connected) return;
  connected = true;
  capabilities = new Set(message.capabilities ?? []);
  void activation.then(() => flushAfterReady(from));
}

function flushAfterReady(from: Socket): void {
  // activate() is asynchronous: the connection may have been replaced or closed meanwhile.
  if (socket !== from || stopping) return;
  // ready must follow helloAck and precede every business message.
  from.send(JSON.stringify({ op: 'ready' }));
  readySent = true;
  reconnectAttempt = 0;
  for (const queued of outbox.splice(0)) from.send(JSON.stringify(queued));
  requestDisplay();
  requestMic();
  events.emit('ready', undefined);
}

function onHostError(message: Extract<HostMessage, { op: 'error' }>): void {
  const error: HostError = { code: message.code, message: message.message };
  writeLine(2, `[slashvibe] the app is closing the connection: ${error.code}: ${error.message}`);
  events.emit('host.error', error);
  if (error.code !== 'invalidMessage') {
    givingUp = true;
    return;
  }
  violationsInARow += 1;
  if (violationsInARow >= MAX_VIOLATIONS_IN_A_ROW) {
    writeLine(
      2,
      `[slashvibe] ${violationsInARow} protocol violations in a row; exiting instead of reconnecting again`,
    );
    givingUp = true;
  }
}

function onClosed(): void {
  socket = null;
  connected = false;
  readySent = false;
  // A real disconnect ends the display session and the microphone subscription.
  endSessionLocally();
  setMicSubscribed(false);
  if (stopping) return;
  if (givingUp) {
    // The app relaunches an enabled plugin, with a fresh token.
    void finish(1);
    return;
  }
  const delay = Math.min(RECONNECT_FIRST_MS * 2 ** reconnectAttempt, RECONNECT_MAX_MS);
  reconnectAttempt += 1;
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    connect();
  }, delay);
}

function onBinary(buffer: ArrayBuffer): void {
  if (buffer.byteLength === 0) return;
  // Any other op byte comes from a newer host.
  if (new Uint8Array(buffer)[0] !== BINARY_OPS.micAudioFrame) return;
  if (!mic.subscribed || !mic.format) return;
  events.emit('mic.frame', { pcm: Buffer.from(buffer, 1), format: mic.format });
}

// ---- Shutdown and exit ----

function beginShutdown(): Promise<void> {
  stopping ??= finish(0);
  return stopping;
}

async function finish(exitCode: number): Promise<void> {
  reconnectTimer = clear(reconnectTimer);
  endSessionLocally();
  mic.wanted = false;
  mic.retry = clear(mic.retry);
  const current = socket;
  socket = null;
  connected = false;
  readySent = false;
  current?.close();
  let budget: NodeJS.Timeout | undefined;
  const deactivated = Promise.resolve()
    .then(() => extension?.deactivate())
    .then(
      () => true,
      (error: unknown) => {
        report('deactivate() threw', error);
        return true;
      },
    );
  const timedOut = new Promise<false>((resolve) => {
    budget = setTimeout(() => resolve(false), DEACTIVATE_BUDGET_MS);
  });
  const completed = await Promise.race([deactivated, timedOut]);
  if (budget) clearTimeout(budget);
  if (!completed) {
    log(`deactivate() did not finish within ${DEACTIVATE_BUDGET_MS} ms; exiting without it`, 'error');
  }
  await flushOutput();
  process.exit(exitCode);
}

function flushOutput(): Promise<void> {
  return new Promise((resolve) => {
    let pending = 2;
    let settled = false;
    const settle = (): void => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve();
    };
    const timer = setTimeout(settle, EXIT_FLUSH_MS);
    const flushed = (): void => {
      pending -= 1;
      if (pending === 0) settle();
    };
    // The callbacks run once everything written before them has left the process.
    process.stdout.write('', flushed);
    process.stderr.write('', flushed);
  });
}

// ---- Display session ----

const display = {
  wanted: false,
  active: false,
  pending: false,
  tree: null as ViewNode | null,
  fps: null as FpsTier | null,
  parameters: null as DisplayParameters | null,
  retryMs: DISPLAY_RETRY_FIRST_MS,
  retry: null as NodeJS.Timeout | null,
  keepAlive: null as NodeJS.Timeout | null,
  /** The row the joystick picked, per list. */
  selected: new Map<string, number>(),
  /** The `selected` the plugin last declared, per list. */
  declared: new Map<string, number>(),
};

function requestDisplay(): void {
  if (stopping || !readySent || !display.wanted || display.active || display.pending || !socket) return;
  if (!capabilities.has('display')) {
    warnOnce('display', 'this version of the app does not offer the device display');
    return;
  }
  display.pending = true;
  send(display.fps === null ? { op: 'displayStart' } : { op: 'displayStart', fps: display.fps });
}

/** Asks for the screen to send pixel frames; `render` asks for it to send a component tree. */
function start(fps?: FpsTier): void {
  if (fps !== undefined && !(FPS_TIERS as readonly number[]).includes(fps)) {
    // Any other value closes the connection.
    report(`device.start(${fps}) was ignored`, new RangeError('the frame rate must be 15, 30, 45 or 60'));
    return;
  }
  display.fps = fps ?? null;
  display.wanted = true;
  requestDisplay();
}

function scheduleDisplayRetry(): void {
  if (stopping || !display.wanted || display.retry) return;
  const delay = display.retryMs;
  display.retryMs = Math.min(display.retryMs * 2, DISPLAY_RETRY_MAX_MS);
  display.retry = setTimeout(() => {
    display.retry = null;
    requestDisplay();
  }, delay);
  // The socket, not a retry timer, is what keeps the process alive.
  display.retry.unref();
}

function stopKeepAlive(): void {
  if (display.keepAlive) clearInterval(display.keepAlive);
  display.keepAlive = null;
}

function startKeepAlive(): void {
  stopKeepAlive();
  display.keepAlive = setInterval(pushView, VIEW_KEEPALIVE_MS);
  display.keepAlive.unref();
}

function pushView(): void {
  const tree = display.tree;
  if (stopping || !display.active || !tree || !socket || !capabilities.has('view')) return;
  const message: DisplayViewMessage = { op: 'displayView', tree: withSelection(tree) };
  socket.send(JSON.stringify(message));
}

function render(tree: ViewNode): void {
  // A message without a tree closes the connection.
  if (tree === undefined || tree === null) {
    report('device.render(tree) was called without a tree', new TypeError('nothing was sent'));
    return;
  }
  display.tree = tree;
  display.wanted = true;
  if (display.active) {
    pushView();
    startKeepAlive();
  } else {
    requestDisplay();
  }
}

function stopDisplay(): void {
  display.wanted = false;
  display.tree = null;
  display.fps = null;
  display.pending = false;
  if (!display.active) {
    display.retry = clear(display.retry);
    return;
  }
  endSessionLocally();
  send({ op: 'displayStop' });
}

function sendFrame(jpeg: Uint8Array): void {
  const parameters = display.parameters;
  if (stopping || !display.active || !socket) return;
  if (parameters && jpeg.byteLength > parameters.maxFrameBytes) {
    log(`frame dropped: ${jpeg.byteLength} bytes is over the ${parameters.maxFrameBytes}-byte limit`, 'error');
    return;
  }
  if (!capabilities.has('display')) return;
  sendBinary(BINARY_OPS.displayFrame, jpeg);
}

function sendSpeaker(pcm: Uint8Array): void {
  if (stopping || !display.active || !socket) return;
  if (!capabilities.has('speaker')) {
    warnOnce('speaker', 'this version of the app does not offer the device speaker');
    return;
  }
  sendBinary(BINARY_OPS.speakerPCM, pcm);
}

function onDisplayStarted(message: Extract<HostMessage, { op: 'displayStarted' }>): void {
  display.pending = false;
  // stop() arrived while the request was in flight: hand the session straight back.
  if (!display.wanted || stopping) {
    send({ op: 'displayStop' });
    return;
  }
  display.active = true;
  display.parameters = {
    width: message.width,
    height: message.height,
    logicalWidth: message.logicalWidth,
    logicalHeight: message.logicalHeight,
    format: message.format,
    maxFrameBytes: message.maxFrameBytes,
    fps: message.fps,
  };
  display.retry = clear(display.retry);
  display.retryMs = DISPLAY_RETRY_FIRST_MS;
  // Checked here, not in render(): activate() runs before the handshake, when no
  // capability is known yet.
  if (display.tree) {
    if (capabilities.has('view')) {
      pushView();
      startKeepAlive();
    } else {
      warnOnce('view', 'this version of the app cannot draw component trees; send pixel frames instead');
    }
  }
  events.emit('device.visible', true);
}

function onDisplayDenied(reason: DisplayStartDeniedReason): void {
  display.pending = false;
  events.emit('device.denied', reason);
  scheduleDisplayRetry();
}

function onDisplayStopped(reason: DisplayStoppedReason): void {
  const wasActive = display.active;
  display.pending = false;
  display.active = false;
  display.parameters = null;
  display.retry = clear(display.retry);
  stopKeepAlive();
  events.emit('device.stopped', reason);
  if (wasActive) events.emit('device.visible', false);
  // The plugin asked for this, or the app is quitting: nothing to retry.
  // Switched away: the user picked another display source and retrying only
  // earns busy. `displayAvailable` fires when this plugin is selected again.
  if (reason === 'pluginRequested' || reason === 'hostStopping' || reason === 'switched') return;
  scheduleDisplayRetry();
}

function onDisplayAvailable(): void {
  if (display.active || display.pending) return;
  display.retry = clear(display.retry);
  display.retryMs = DISPLAY_RETRY_FIRST_MS;
  requestDisplay();
}

function onFrameRejected(reason: FrameRejectionReason): void {
  log(`display frame rejected: ${reason}`, 'error');
  events.emit('device.frameRejected', reason);
}

/** Ends the session on this side without waiting for the host: the plugin called stop(), or the host is gone. */
function endSessionLocally(): void {
  const wasActive = display.active;
  display.pending = false;
  display.active = false;
  display.parameters = null;
  display.retry = clear(display.retry);
  display.retryMs = DISPLAY_RETRY_FIRST_MS;
  stopKeepAlive();
  if (wasActive) events.emit('device.visible', false);
}

// ---- Component-tree selection ----

interface FoundList {
  node: ListNode;
  key: string;
}

function findList(node: ViewNode | undefined, trail: number[] = []): FoundList | null {
  if (!node) return null;
  if (node.type === 'list') return { node, key: trail.join('.') };
  if (node.type !== 'stack') return null;
  const children = node.children ?? [];
  for (let index = 0; index < children.length; index += 1) {
    const found = findList(children[index], [...trail, index]);
    if (found) return found;
  }
  return null;
}

function patchSelected(tree: ViewNode, list: ListNode, selected: number): ViewNode {
  const copy = (node: ViewNode): ViewNode => {
    if (node === list) return { ...node, selected };
    if (node.type === 'stack' && node.children) return { ...node, children: node.children.map(copy) };
    return node;
  };
  return copy(tree);
}

/** Sends the first list of the tree with the row the joystick picked, or the plugin's own. */
function withSelection(tree: ViewNode): ViewNode {
  const found = findList(tree);
  if (!found) return tree;
  const count = found.node.items?.length ?? 0;
  const declared = found.node.selected;
  // A tree that repeats the `selected` the plugin already declared is the same
  // tree resent: the row the joystick moved to must survive it. A new value
  // means the plugin moved the selection itself, and that wins.
  if (typeof declared === 'number' && Number.isInteger(declared) && declared !== display.declared.get(found.key)) {
    display.declared.set(found.key, declared);
    display.selected.set(found.key, declared);
  }
  if (count === 0) return tree;
  const current = display.selected.get(found.key) ?? 0;
  const selected = Math.min(Math.max(current, 0), count - 1);
  display.selected.set(found.key, selected);
  return found.node.selected === selected ? tree : patchSelected(tree, found.node, selected);
}

function moveSelection(delta: number): boolean {
  const found = display.tree ? findList(display.tree) : null;
  if (!found) return false;
  const count = found.node.items?.length ?? 0;
  if (count === 0) return true;
  const key = found.key;
  const current = display.selected.get(key) ?? 0;
  const next = Math.min(Math.max(current + delta, 0), count - 1);
  if (next !== current) {
    display.selected.set(key, next);
    pushView();
    events.emit('device.select', next);
  }
  return true;
}

// ---- Input ----

let lastDirection: JoystickDirection = 'center';

function onKeyState(message: Extract<HostMessage, { op: 'keyState' }>): void {
  const event: KeyEvent = {
    key: message.key,
    pressed: message.pressed,
    sequence: message.sequence,
    eventTimeMs: message.eventTimeMs,
    generation: message.generation,
  };
  events.emit('device.keyEvent', event);
  if (event.pressed) return;
  const click: DeviceKeyClick = { key: `KEY${event.key}` as DeviceKeyClick['key'], action: 'click' };
  events.emit('device.key', click);
}

function onJoystickState(message: Extract<HostMessage, { op: 'joystickState' }>): void {
  const event: JoystickEvent = {
    sequence: message.sequence,
    eventTimeMs: message.eventTimeMs,
    generation: message.generation,
  };
  if (message.direction !== undefined) event.direction = message.direction;
  if (message.reset !== undefined) event.reset = message.reset;
  events.emit('device.joystick', event);
  if (event.reset) {
    lastDirection = 'center';
    return;
  }
  const direction = event.direction;
  if (!direction || direction === lastDirection) return;
  lastDirection = direction;
  if (direction === 'center') return;
  if ((direction === 'up' || direction === 'down') && moveSelection(direction === 'up' ? -1 : 1)) return;
  const click: DeviceKeyClick = { key: direction.toUpperCase() as DeviceKeyClick['key'], action: 'click' };
  events.emit('device.key', click);
}

// ---- Microphone ----

const mic = {
  wanted: false,
  /** The source the plugin asked for; meaningful only while `wanted`. */
  origin: null as MicOrigin | null,
  subscribed: false,
  /** The source of the active subscription; null when not subscribed. */
  subscribedOrigin: null as MicOrigin | null,
  format: null as MicFormat | null,
  retryMs: MIC_RETRY_FIRST_MS,
  retry: null as NodeJS.Timeout | null,
};

function requestMic(): void {
  if (stopping || !readySent || !mic.wanted || mic.subscribed || mic.origin === null || !socket) return;
  if (!capabilities.has('mic')) {
    warnOnce('mic', 'this version of the app does not offer a microphone');
    return;
  }
  send({ op: 'micSubscribe', source: mic.origin });
}

function scheduleMicRetry(): void {
  if (stopping || !mic.wanted || mic.retry) return;
  const delay = mic.retryMs;
  mic.retryMs = Math.min(mic.retryMs * 2, MIC_RETRY_MAX_MS);
  mic.retry = setTimeout(() => {
    mic.retry = null;
    requestMic();
  }, delay);
  mic.retry.unref();
}

function setMicSubscribed(subscribed: boolean): void {
  mic.subscribed = subscribed;
  if (!subscribed) {
    mic.subscribedOrigin = null;
    mic.format = null;
  }
}

function onMicSubscribed(message: Extract<HostMessage, { op: 'micSubscribed' }>): void {
  mic.retry = clear(mic.retry);
  mic.retryMs = MIC_RETRY_FIRST_MS;
  // unsubscribe() arrived while the request was in flight: give the subscription straight back.
  if (!mic.wanted || stopping) {
    send({ op: 'micUnsubscribe' });
    return;
  }
  // subscribe(otherSource) arrived while the request was in flight: move to the source asked for now.
  const origin = mic.origin;
  if (origin !== null && origin !== message.source) {
    send({ op: 'micSubscribe', source: origin });
    return;
  }
  mic.subscribed = true;
  mic.subscribedOrigin = message.source;
  mic.format = { sampleRate: message.sampleRate, channels: message.channels, encoding: message.encoding };
  events.emit('mic.subscribed', mic.format);
}

function onMicEnded(name: 'mic.denied' | 'mic.stopped', reason: MicReason): void {
  setMicSubscribed(false);
  events.emit(name, reason);
  scheduleMicRetry();
}

function onLanguageChanged(next: Language): void {
  language = next;
  events.emit('language.changed', next);
}

// ---- Entry point ----

function run(plugin: Extension): void {
  extension = plugin;
  const context: PluginContext = { dataPath: DATA_DIR, state };
  process.on('SIGTERM', () => {
    void beginShutdown();
  });
  process.on('SIGINT', () => {
    void beginShutdown();
  });
  // activate() runs once per process. A reconnect waits on the same promise,
  // so `ready` is sent again without running activate() again.
  // The promise never rejects: a connection that completes its handshake while
  // activate() is failing must not run into the same rejection.
  activation = Promise.resolve()
    .then(() => plugin.activate(context))
    .catch((error: unknown) => {
      report('activate() failed; exiting', error);
      process.exit(1);
    });
  connect();
}

const slashvibe: SlashVibe = {
  run,
  get ready() {
    return readySent;
  },
  get capabilities() {
    return capabilities;
  },
  onReady: (listener) => events.on('ready', () => listener()),
  onHostError: (listener) => events.on('host.error', listener),
  device: {
    start,
    render,
    sendFrame,
    sendSpeaker,
    stop: stopDisplay,
    get parameters() {
      return display.parameters;
    },
    onKey: (listener) => events.on('device.key', listener),
    onKeyEvent: (listener) => events.on('device.keyEvent', listener),
    onJoystick: (listener) => events.on('device.joystick', listener),
    onVisible: (listener) => events.on('device.visible', (visible) => {
      if (visible) listener();
    }),
    onHidden: (listener) => events.on('device.visible', (visible) => {
      if (!visible) listener();
    }),
    onSelect: (listener) => events.on('device.select', listener),
    onDenied: (listener) => events.on('device.denied', listener),
    onStopped: (listener) => events.on('device.stopped', listener),
    onFrameRejected: (listener) => events.on('device.frameRejected', listener),
  },
  mic: {
    subscribe: (origin) => {
      const switches = mic.subscribed && mic.origin !== origin;
      mic.wanted = true;
      mic.origin = origin;
      // A plugin holds one subscription: the host moves it to the new source and answers again.
      if (switches) send({ op: 'micSubscribe', source: origin });
      else requestMic();
    },
    unsubscribe: () => {
      mic.wanted = false;
      mic.retry = clear(mic.retry);
      mic.retryMs = MIC_RETRY_FIRST_MS;
      if (mic.subscribed) send({ op: 'micUnsubscribe' });
      setMicSubscribed(false);
    },
    get subscribed() {
      return mic.subscribed;
    },
    get origin() {
      return mic.subscribedOrigin;
    },
    get format() {
      return mic.format;
    },
    onSubscribed: (listener) => events.on('mic.subscribed', listener),
    onFrame: (listener) => events.on('mic.frame', ({ pcm, format }) => listener(pcm, format)),
    onDenied: (listener) => events.on('mic.denied', listener),
    onStopped: (listener) => events.on('mic.stopped', listener),
  },
  page: {
    post: (data) => {
      // JSON.stringify drops undefined, which would leave the message without its data field.
      if (data === undefined) report('page.post(data) was called without data', new TypeError('nothing was sent'));
      else send({ op: 'pagePost', data });
    },
    onMessage: (listener) => events.on('page.message', listener),
  },
  sidebar: {
    setBadge: (text) => send({ op: 'badge', text: text === null ? null : String(text) }),
  },
  config: {
    get: (key) => config[key],
    onChange: (listener) => events.on('config.changed', listener),
  },
  env: {
    get language() {
      return language;
    },
    onLanguageChange: (listener) => events.on('language.changed', listener),
    get configPath() {
      return CONFIG_FILE;
    },
    get dataPath() {
      return DATA_DIR;
    },
  },
  link: {
    onMessage: (listener) => events.on('link.message', listener),
    send: (op, fields = {}) => send({ op, ...fields } as unknown as PluginToHostMessage),
  },
  log,
};

export = slashvibe;
