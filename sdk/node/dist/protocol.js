"use strict";
/**
 * PluginLink v1: wire constants and message shapes.
 *
 * The wire contract is owned by the host. Its authoritative specification is
 * docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md; the English reference for
 * plugin authors is sdk/docs/protocol.md. Every constant here is pinned to that page by
 * the tests under sdk/node/test and to the host codec by Tests/.../PluginSDKDocsTests.
 */
Object.defineProperty(exports, "__esModule", { value: true });
exports.VIEW_LIMITS = exports.LIMITS = exports.TIME = exports.ERROR_CODES = exports.FPS_TIERS = exports.CAPABILITIES = exports.BINARY_OPS = exports.OPS = exports.PROTOCOL_VERSION = void 0;
exports.PROTOCOL_VERSION = 1;
/** Every op with its direction. Adding an op is a protocol change: update the spec first. */
exports.OPS = {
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
};
/** First byte of a binary frame; the payload follows with no other header. */
exports.BINARY_OPS = {
    displayFrame: 0x01,
    micAudioFrame: 0x02,
    speakerPCM: 0x03,
};
exports.CAPABILITIES = ['display', 'input', 'mic', 'speaker', 'page', 'view'];
exports.FPS_TIERS = [15, 30, 45, 60];
exports.ERROR_CODES = ['unauthorized', 'unsupportedVersion', 'invalidMessage'];
/** Protocol timeouts and limits, in milliseconds unless the name says otherwise. */
exports.TIME = {
    helloTimeoutMs: 5_000,
    pingIntervalMs: 5_000,
    pongTimeoutMs: 5_000,
    shutdownGraceMs: 2_000,
    stopTimeoutMs: 5_000,
    frameKeepAliveMs: 2_000,
    viewRenderIntervalMs: 100,
};
exports.LIMITS = {
    badgeLength: 8,
    viewNodes: 200,
    viewListItems: 50,
    viewTextLength: 500,
};
/** Device limits a tree must stay within; the host rejects the whole tree otherwise. */
exports.VIEW_LIMITS = {
    nodes: exports.LIMITS.viewNodes,
    listItems: exports.LIMITS.viewListItems,
    textLength: exports.LIMITS.viewTextLength,
};
