/**
 * PluginLink v1: wire constants and message shapes.
 *
 * The wire contract is owned by the host. Its authoritative specification is
 * docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md; the English reference for
 * plugin authors is sdk/docs/protocol.md. Every constant here is pinned to that page by
 * the tests under sdk/node/test and to the host codec by Tests/.../PluginSDKDocsTests.
 */

export type Direction = 'plugin-to-host' | 'host-to-plugin';

export const PROTOCOL_VERSION = 1;

/** Every op with its direction. Adding an op is a protocol change: update the spec first. */
export const OPS = {
  hello: 'plugin-to-host',
  ready: 'plugin-to-host',
  pong: 'plugin-to-host',
  displayStart: 'plugin-to-host',
  displayStop: 'plugin-to-host',
  micSubscribe: 'plugin-to-host',
  micUnsubscribe: 'plugin-to-host',
  pagePost: 'plugin-to-host',
  badge: 'plugin-to-host',
  displayView: 'plugin-to-host',
  helloAck: 'host-to-plugin',
  error: 'host-to-plugin',
  shutdown: 'host-to-plugin',
  ping: 'host-to-plugin',
  displayAvailable: 'host-to-plugin',
  displayStartDenied: 'host-to-plugin',
  displayStarted: 'host-to-plugin',
  displayStopped: 'host-to-plugin',
  displayFrameRejected: 'host-to-plugin',
  joystickState: 'host-to-plugin',
  keyState: 'host-to-plugin',
  micSubscribed: 'host-to-plugin',
  micSubscribeDenied: 'host-to-plugin',
  micStopped: 'host-to-plugin',
  pageMessage: 'host-to-plugin',
  languageChanged: 'host-to-plugin',
} as const satisfies Record<string, Direction>;

export type Op = keyof typeof OPS;

/** First byte of a binary frame; the payload follows with no other header. */
export const BINARY_OPS = {
  displayFrame: 0x01,
  micAudioFrame: 0x02,
  speakerPCM: 0x03,
} as const;

export const CAPABILITIES = ['display', 'input', 'mic', 'speaker', 'page', 'view'] as const;
export type Capability = (typeof CAPABILITIES)[number];

export const FPS_TIERS = [15, 30, 45, 60] as const;
export type FpsTier = (typeof FPS_TIERS)[number];

export const ERROR_CODES = ['unauthorized', 'unsupportedVersion', 'invalidMessage'] as const;
export type ErrorCode = (typeof ERROR_CODES)[number];

export type DisplayStartDeniedReason = 'busy' | 'deviceUnavailable';
export type DisplayStoppedReason = 'pluginRequested' | 'deviceUnavailable' | 'switched' | 'hostStopping';
export type FrameRejectionReason = 'tooLarge' | 'malformed' | 'progressive' | 'sizeMismatch' | 'invalidView';
/** Where a microphone subscription captures from. A plugin holds one subscription at a time. */
export type MicOrigin = 'deviceMic' | 'systemMic';
export type MicReason = 'deviceUnavailable' | 'inputUnavailable' | 'permissionDenied' | 'interrupted';
export type JoystickDirection = 'center' | 'left' | 'right' | 'up' | 'down';
export type Language = 'en' | 'zh-Hans';

/** Protocol timeouts and limits, in milliseconds unless the name says otherwise. */
export const TIME = {
  helloTimeoutMs: 5_000,
  pingIntervalMs: 5_000,
  pongTimeoutMs: 5_000,
  shutdownGraceMs: 2_000,
  stopTimeoutMs: 5_000,
  frameKeepAliveMs: 2_000,
  viewRenderIntervalMs: 100,
} as const;

export const LIMITS = {
  badgeLength: 8,
  viewNodes: 200,
  viewListItems: 50,
  viewTextLength: 500,
} as const;

export type JsonValue = null | boolean | number | string | JsonValue[] | { [key: string]: JsonValue };

// ---- Messages, plugin to host ----

export interface HelloMessage {
  op: 'hello';
  protocolVersion: number;
  token: string;
}

export interface DisplayStartMessage {
  op: 'displayStart';
  /** Omit for the host default (30). Anything outside FPS_TIERS is a protocol violation. */
  fps?: FpsTier;
}

export interface DisplayViewMessage {
  op: 'displayView';
  tree: ViewNode;
}

export interface PagePostMessage {
  op: 'pagePost';
  data: JsonValue;
}

export interface BadgeMessage {
  op: 'badge';
  /** null, an empty string or an omitted field all clear the badge. */
  text: string | null;
}

export type PluginToHostMessage =
  | HelloMessage
  | { op: 'ready' }
  | { op: 'pong' }
  | DisplayStartMessage
  | { op: 'displayStop' }
  | { op: 'micSubscribe'; source: MicOrigin }
  | { op: 'micUnsubscribe' }
  | PagePostMessage
  | BadgeMessage
  | DisplayViewMessage;

// ---- Messages, host to plugin ----

export interface HelloAckMessage {
  op: 'helloAck';
  protocolVersion: number;
  /** Absent or null means an older host that supports nothing: treat as empty. */
  capabilities?: string[] | null;
}

export interface HostErrorMessage {
  op: 'error';
  code: ErrorCode;
  message: string;
}

export interface DisplayParameters {
  /** Width in pixels of each frame you must send. */
  width: number;
  height: number;
  /** Size of the logical, landscape canvas your content is designed for. */
  logicalWidth: number;
  logicalHeight: number;
  format: string;
  maxFrameBytes: number;
  fps: number;
}

export type HostMessage =
  | HelloAckMessage
  | HostErrorMessage
  | { op: 'shutdown' }
  | { op: 'ping' }
  | { op: 'displayAvailable' }
  | ({ op: 'displayStarted' } & DisplayParameters)
  | { op: 'displayStartDenied'; reason: DisplayStartDeniedReason }
  | { op: 'displayStopped'; reason: DisplayStoppedReason }
  | { op: 'displayFrameRejected'; reason: FrameRejectionReason }
  | { op: 'joystickState'; direction?: JoystickDirection; reset?: true; sequence: number; eventTimeMs: number; generation: number }
  | { op: 'keyState'; key: number; pressed: boolean; sequence: number; eventTimeMs: number; generation: number }
  | { op: 'micSubscribed'; sampleRate: number; channels: number; encoding: string; source: MicOrigin }
  | { op: 'micSubscribeDenied'; reason: MicReason }
  | { op: 'micStopped'; reason: MicReason }
  | { op: 'pageMessage'; data: JsonValue }
  | { op: 'languageChanged'; language: Language };

/** Messages the host may send that this library version does not know. */
export type UnknownHostMessage = { op: string } & Record<string, unknown>;

// ---- Component tree (displayView) ----

export type Tone = 'normal' | 'accent' | 'warning' | 'error';

export interface StackNode {
  type: 'stack';
  /** Default `vertical`. */
  axis?: 'vertical' | 'horizontal';
  /** Gap between children. Default 12, clamped to 0…200. */
  spacing?: number;
  children?: ViewNode[];
}

export interface TextNode {
  type: 'text';
  text?: string;
  /** Default `body`. */
  style?: 'title' | 'body' | 'caption';
  /** Default `normal`. */
  tone?: Tone;
}

export interface ListItem {
  title?: string;
  caption?: string;
  tone?: Tone;
}

export interface ListNode {
  type: 'list';
  items?: ListItem[];
  /** Index of the selected row. A non-integer means nothing is selected. */
  selected?: number;
}

export interface StatNode {
  type: 'stat';
  /** Integers are shown as such; other numbers are shown as decimals. */
  value?: string | number;
  label?: string;
}

export interface ProgressNode {
  type: 'progress';
  /** Clamped to 0…1. */
  value?: number;
  /** `ring` draws a ring; anything else draws a bar. */
  style?: 'ring';
}

export interface TimerNode {
  type: 'timer';
  /** ISO 8601. A value that does not parse is ignored. */
  until?: string;
  since?: string;
  /** `large` enlarges the digits. */
  style?: 'large';
}

export interface IconNode {
  type: 'icon';
  /** Built-in icon name. */
  name?: string;
}

export interface ImageNode {
  type: 'image';
  /** Path inside the plugin directory. A path that escapes it rejects the whole tree. */
  path: string;
}

export interface KeyHint {
  key?: string;
  label?: string;
}

export interface HintsNode {
  type: 'hints';
  items?: KeyHint[];
}

export type ViewNode =
  | StackNode
  | TextNode
  | ListNode
  | StatNode
  | ProgressNode
  | TimerNode
  | IconNode
  | ImageNode
  | HintsNode;

/** Device limits a tree must stay within; the host rejects the whole tree otherwise. */
export const VIEW_LIMITS = {
  nodes: LIMITS.viewNodes,
  listItems: LIMITS.viewListItems,
  textLength: LIMITS.viewTextLength,
} as const;
