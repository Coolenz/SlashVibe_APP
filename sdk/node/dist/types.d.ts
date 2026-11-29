/**
 * Types of the public API. Plugin code imports them from "slashvibe/types";
 * the functions and objects they describe are the default export of "slashvibe".
 */
import type { DisplayParameters, DisplayStartDeniedReason, DisplayStoppedReason, FpsTier, FrameRejectionReason, HostMessage, JoystickDirection, JsonValue, Language, MicOrigin, MicReason, ViewNode } from './protocol';
export interface PluginState {
    get(key: string): unknown;
    set(key: string, value: unknown): void;
}
export interface PluginContext {
    /** Absolute path of the plugin's data directory, or null when the app did not provide one. */
    dataPath: string | null;
    state: PluginState;
}
export interface Extension {
    /** Runs once per process, after the handshake and before `ready` is sent. Return once initialized. */
    activate(context: PluginContext): void | Promise<void>;
    /** Runs when the app wants the process to exit. Reap child processes and close files here. */
    deactivate(): void | Promise<void>;
}
export interface Subscription {
    dispose(): void;
}
/** High-level key click. KEY1–KEY3 fire on release; joystick directions fire on a change. */
export interface DeviceKeyClick {
    key: 'KEY1' | 'KEY2' | 'KEY3' | 'UP' | 'DOWN' | 'LEFT' | 'RIGHT';
    action: 'click';
}
export interface KeyEvent {
    /** 1, 2 or 3. */
    key: number;
    pressed: boolean;
    sequence: number;
    eventTimeMs: number;
    generation: number;
}
/** Exactly one of `direction` and `reset` is present. The joystick has no
 * press source on the current device, so there is no click event. */
export interface JoystickEvent {
    direction?: JoystickDirection;
    reset?: true;
    sequence: number;
    eventTimeMs: number;
    generation: number;
}
export interface MicFormat {
    sampleRate: number;
    channels: number;
    encoding: string;
}
export interface ConfigChange {
    key: string;
    /** undefined when the key was removed from the config file. */
    value: JsonValue | undefined;
}
/** Sent by the host as the last frame before it closes the connection. */
export interface HostError {
    code: 'unauthorized' | 'unsupportedVersion' | 'invalidMessage';
    message: string;
}
export type LogLevel = 'debug' | 'info' | 'warn' | 'error';
export interface SlashVibe {
    /** Connect to the app. Call it once, at the end of your entry file. */
    run(extension: Extension): void;
    /** True once `ready` was sent on the current connection, which is when the app shows the plugin as running. */
    readonly ready: boolean;
    /** Capabilities the host advertised in `helloAck`. Empty until the handshake completes. */
    readonly capabilities: ReadonlySet<string>;
    /** Fires after each handshake: once at startup and again after every reconnect. */
    onReady(listener: () => void): Subscription;
    /**
     * The host is closing the connection. After `invalidMessage` the library reconnects;
     * after `unauthorized` or `unsupportedVersion` the process exits.
     */
    onHostError(listener: (error: HostError) => void): Subscription;
    device: {
        /**
         * Ask for the screen to send your own JPEG frames. Call it again after `stop()`. The library keeps
         * asking while the screen is busy or no device is connected.
         */
        start(fps?: FpsTier): void;
        /** Describe the screen with a component tree. The host draws it and keeps it alive while visible. */
        render(tree: ViewNode): void;
        /** Send one complete baseline JPEG of `width × height` as announced in `displayStarted`. */
        sendFrame(jpeg: Uint8Array): void;
        /** Send speaker audio: 32 kHz, mono, 16-bit signed little-endian PCM. Send 20 ms every 20 ms. */
        sendSpeaker(pcm: Uint8Array): void;
        /** Release the screen. `onHidden` fires at once; `onStopped` with `pluginRequested` once the host confirms. */
        stop(): void;
        /** Parameters of the active display session, or null when there is none. */
        readonly parameters: DisplayParameters | null;
        onKey(listener: (click: DeviceKeyClick) => void): Subscription;
        onKeyEvent(listener: (event: KeyEvent) => void): Subscription;
        onJoystick(listener: (event: JoystickEvent) => void): Subscription;
        onVisible(listener: () => void): Subscription;
        onHidden(listener: () => void): Subscription;
        /** The selected row of the first list in the tree changed through joystick up/down. */
        onSelect(listener: (index: number) => void): Subscription;
        /** The host refused a `displayStart`. The library retries on its own. */
        onDenied(listener: (reason: DisplayStartDeniedReason) => void): Subscription;
        /** The host ended the display session. `pluginRequested` answers your own `stop()`. */
        onStopped(listener: (reason: DisplayStoppedReason) => void): Subscription;
        /** A frame or component tree was dropped as invalid. */
        onFrameRejected(listener: (reason: FrameRejectionReason) => void): Subscription;
    };
    mic: {
        /**
         * Ask for one source: `deviceMic` is the device's own microphone, `systemMic` is the Mac's
         * current default input. You hold one subscription at a time; subscribing to the other source
         * switches it. Idempotent. The library asks again for you while the source is unavailable.
         */
        subscribe(origin: MicOrigin): void;
        unsubscribe(): void;
        readonly subscribed: boolean;
        /** Source of the active subscription, or null when not subscribed. */
        readonly origin: MicOrigin | null;
        /** Format of the audio frames, or null when not subscribed. */
        readonly format: MicFormat | null;
        /** The host confirmed the subscription: frames are about to arrive. Also fires after a resubscribe. */
        onSubscribed(listener: (format: MicFormat) => void): Subscription;
        /** `pcm` is 20 ms of 16-bit signed little-endian samples: 640 bytes at 16 kHz mono. */
        onFrame(listener: (pcm: Buffer, format: MicFormat) => void): Subscription;
        onDenied(listener: (reason: MicReason) => void): Subscription;
        onStopped(listener: (reason: MicReason) => void): Subscription;
    };
    page: {
        /** Deliver `data` to the plugin's web page: its `window.slashvibe.onMessage` listeners receive it. */
        post(data: JsonValue): void;
        onMessage(listener: (data: JsonValue) => void): Subscription;
    };
    sidebar: {
        /** Text next to the plugin in the app sidebar. null or '' clears it. The app keeps the first 8 characters. */
        setBadge(text: string | null): void;
    };
    config: {
        /** Effective value of a key declared in `manifest.json` `config`, or undefined. */
        get(key: string): JsonValue | undefined;
        /** Fires for every key whose value changed in the config file. */
        onChange(listener: (change: ConfigChange) => void): Subscription;
    };
    env: {
        /** App interface language: 'en' or 'zh-Hans'. */
        readonly language: Language;
        onLanguageChange(listener: (language: Language) => void): Subscription;
        readonly configPath: string | null;
        readonly dataPath: string | null;
    };
    link: {
        /** Every message the host sends, including ops this library does not know. */
        onMessage(listener: (message: HostMessage) => void): Subscription;
        /** Send a raw control message. Queued until `ready`; dropped once the app asked for shutdown. */
        send(op: string, fields?: Record<string, unknown>): void;
    };
    /** Write a line to the plugin's Output tab in the app. */
    log(message: unknown, level?: LogLevel): void;
}
