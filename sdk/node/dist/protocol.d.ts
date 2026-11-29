/**
 * PluginLink v1: wire constants and message shapes.
 *
 * The wire contract is owned by the host. Its authoritative specification is
 * docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md; the English reference for
 * plugin authors is sdk/docs/protocol.md. Every constant here is pinned to that page by
 * the tests under sdk/node/test and to the host codec by Tests/.../PluginSDKDocsTests.
 */
export type Direction = 'plugin-to-host' | 'host-to-plugin';
export declare const PROTOCOL_VERSION = 1;
/** Every op with its direction. Adding an op is a protocol change: update the spec first. */
export declare const OPS: {
    readonly hello: "plugin-to-host";
    readonly ready: "plugin-to-host";
    readonly pong: "plugin-to-host";
    readonly displayStart: "plugin-to-host";
    readonly displayStop: "plugin-to-host";
    readonly micSubscribe: "plugin-to-host";
    readonly micUnsubscribe: "plugin-to-host";
    readonly pagePost: "plugin-to-host";
    readonly badge: "plugin-to-host";
    readonly displayView: "plugin-to-host";
    readonly helloAck: "host-to-plugin";
    readonly error: "host-to-plugin";
    readonly shutdown: "host-to-plugin";
    readonly ping: "host-to-plugin";
    readonly displayAvailable: "host-to-plugin";
    readonly displayStartDenied: "host-to-plugin";
    readonly displayStarted: "host-to-plugin";
    readonly displayStopped: "host-to-plugin";
    readonly displayFrameRejected: "host-to-plugin";
    readonly joystickState: "host-to-plugin";
    readonly keyState: "host-to-plugin";
    readonly micSubscribed: "host-to-plugin";
    readonly micSubscribeDenied: "host-to-plugin";
    readonly micStopped: "host-to-plugin";
    readonly pageMessage: "host-to-plugin";
    readonly languageChanged: "host-to-plugin";
};
export type Op = keyof typeof OPS;
/** First byte of a binary frame; the payload follows with no other header. */
export declare const BINARY_OPS: {
    readonly displayFrame: 1;
    readonly micAudioFrame: 2;
    readonly speakerPCM: 3;
};
export declare const CAPABILITIES: readonly ["display", "input", "mic", "speaker", "page", "view"];
export type Capability = (typeof CAPABILITIES)[number];
export declare const FPS_TIERS: readonly [15, 30, 45, 60];
export type FpsTier = (typeof FPS_TIERS)[number];
export declare const ERROR_CODES: readonly ["unauthorized", "unsupportedVersion", "invalidMessage"];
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
export declare const TIME: {
    readonly helloTimeoutMs: 5000;
    readonly pingIntervalMs: 5000;
    readonly pongTimeoutMs: 5000;
    readonly shutdownGraceMs: 2000;
    readonly stopTimeoutMs: 5000;
    readonly frameKeepAliveMs: 2000;
    readonly viewRenderIntervalMs: 100;
};
export declare const LIMITS: {
    readonly badgeLength: 8;
    readonly viewNodes: 200;
    readonly viewListItems: 50;
    readonly viewTextLength: 500;
};
export type JsonValue = null | boolean | number | string | JsonValue[] | {
    [key: string]: JsonValue;
};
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
export type PluginToHostMessage = HelloMessage | {
    op: 'ready';
} | {
    op: 'pong';
} | DisplayStartMessage | {
    op: 'displayStop';
} | {
    op: 'micSubscribe';
    source: MicOrigin;
} | {
    op: 'micUnsubscribe';
} | PagePostMessage | BadgeMessage | DisplayViewMessage;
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
export type HostMessage = HelloAckMessage | HostErrorMessage | {
    op: 'shutdown';
} | {
    op: 'ping';
} | {
    op: 'displayAvailable';
} | ({
    op: 'displayStarted';
} & DisplayParameters) | {
    op: 'displayStartDenied';
    reason: DisplayStartDeniedReason;
} | {
    op: 'displayStopped';
    reason: DisplayStoppedReason;
} | {
    op: 'displayFrameRejected';
    reason: FrameRejectionReason;
} | {
    op: 'joystickState';
    direction?: JoystickDirection;
    reset?: true;
    sequence: number;
    eventTimeMs: number;
    generation: number;
} | {
    op: 'keyState';
    key: number;
    pressed: boolean;
    sequence: number;
    eventTimeMs: number;
    generation: number;
} | {
    op: 'micSubscribed';
    sampleRate: number;
    channels: number;
    encoding: string;
    source: MicOrigin;
} | {
    op: 'micSubscribeDenied';
    reason: MicReason;
} | {
    op: 'micStopped';
    reason: MicReason;
} | {
    op: 'pageMessage';
    data: JsonValue;
} | {
    op: 'languageChanged';
    language: Language;
};
/** Messages the host may send that this library version does not know. */
export type UnknownHostMessage = {
    op: string;
} & Record<string, unknown>;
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
export type ViewNode = StackNode | TextNode | ListNode | StatNode | ProgressNode | TimerNode | IconNode | ImageNode | HintsNode;
/** Device limits a tree must stay within; the host rejects the whole tree otherwise. */
export declare const VIEW_LIMITS: {
    readonly nodes: 200;
    readonly listItems: 50;
    readonly textLength: 500;
};
