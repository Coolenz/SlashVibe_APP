'use strict';
const crypto = require('node:crypto');
const http = require('node:http');

// Minimal RFC 6455 server for tests. It speaks the handshake and unfragmented
// text and binary frames in both directions, which is all the plugin protocol uses.

const GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

function acceptKey(key) {
  return crypto.createHash('sha1').update(key + GUID).digest('base64');
}

/** Parses the frame at the start of `buffer`; null while the frame is incomplete. */
function parseFrame(buffer) {
  if (buffer.length < 2) return null;
  const opcode = buffer[0] & 0x0f;
  const masked = (buffer[1] & 0x80) !== 0;
  let length = buffer[1] & 0x7f;
  let offset = 2;
  if (length === 126) {
    if (buffer.length < 4) return null;
    length = buffer.readUInt16BE(2);
    offset = 4;
  } else if (length === 127) {
    if (buffer.length < 10) return null;
    length = Number(buffer.readBigUInt64BE(2));
    offset = 10;
  }
  const maskLength = masked ? 4 : 0;
  if (buffer.length < offset + maskLength + length) return null;
  const payload = Buffer.from(buffer.subarray(offset + maskLength, offset + maskLength + length));
  if (masked) {
    const mask = buffer.subarray(offset, offset + 4);
    for (let index = 0; index < payload.length; index += 1) payload[index] ^= mask[index & 3];
  }
  return { opcode, payload, total: offset + maskLength + length };
}

function encodeFrame(opcode, payload) {
  const length = payload.length;
  let header;
  if (length < 126) {
    header = Buffer.from([0x80 | opcode, length]);
  } else if (length < 65_536) {
    header = Buffer.alloc(4);
    header[0] = 0x80 | opcode;
    header[1] = 126;
    header.writeUInt16BE(length, 2);
  } else {
    header = Buffer.alloc(10);
    header[0] = 0x80 | opcode;
    header[1] = 127;
    header.writeBigUInt64BE(BigInt(length), 2);
  }
  return Buffer.concat([header, payload]);
}

function record(frame, at) {
  if (frame.opcode === 0x2) return { kind: 'binary', bytes: frame.payload, at };
  const text = frame.payload.toString('utf8');
  let json;
  try {
    json = JSON.parse(text);
  } catch {
    json = undefined;
  }
  return { kind: 'text', text, json, at };
}

/**
 * Starts a WebSocket endpoint on 127.0.0.1. Every connection records the frames it
 * receives in order: `{ kind: 'text', text, json, at }` or `{ kind: 'binary', bytes, at }`.
 */
async function startWsServer(options = {}) {
  const server = http.createServer();
  const connections = [];

  server.on('upgrade', (request, socket) => {
    const accept = acceptKey(request.headers['sec-websocket-key']);
    socket.write(
      'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
      + `Sec-WebSocket-Accept: ${accept}\r\n\r\n`);
    socket.setNoDelay(true);
    const connection = { socket, frames: [], pending: Buffer.alloc(0), closed: false };
    connections.push(connection);
    socket.on('data', (chunk) => {
      connection.pending = Buffer.concat([connection.pending, chunk]);
      for (;;) {
        const frame = parseFrame(connection.pending);
        if (!frame) break;
        connection.pending = connection.pending.subarray(frame.total);
        const received = record(frame, Date.now());
        connection.frames.push(received);
        if (options.onFrame) options.onFrame(connection, received);
        if (frame.opcode === 0x8) {
          connection.closed = true;
          socket.end(encodeFrame(0x8, Buffer.alloc(0)));
        }
      }
    });
    socket.on('close', () => {
      connection.closed = true;
    });
    socket.on('error', () => {
      // A dropped connection surfaces here; tests cause that on purpose.
    });
    if (options.onConnection) options.onConnection(connection);
  });

  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const open = () => [...connections].reverse().find((connection) => !connection.closed);

  return {
    url: `ws://127.0.0.1:${port}/`,
    connections,
    send: (message) => open()?.socket.write(encodeFrame(0x1, Buffer.from(JSON.stringify(message)))),
    sendBinary: (bytes) => open()?.socket.write(encodeFrame(0x2, bytes)),
    /** Cuts the newest connection without a closing handshake, like a lost socket. */
    drop: () => {
      const connection = open();
      if (!connection) return;
      connection.closed = true;
      connection.socket.destroy();
    },
    close: () => {
      for (const connection of connections) connection.socket.destroy();
      return new Promise((resolve) => server.close(resolve));
    },
  };
}

module.exports = { startWsServer };
