'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const AjvModule = require('ajv/dist/2020');
const {
  REPO_ROOT, SDK_ROOT, collectExamples, loadSchema,
} = require('./helpers/sdk-docs.js');

const Ajv2020 = AjvModule.default ?? AjvModule;

function makeValidators() {
  const ajv = new Ajv2020({ strict: false, allErrors: true });
  // The protocol schema refers to the component-tree schema by file name.
  ajv.addSchema(loadSchema('view.schema.json'), 'view.schema.json');
  return {
    protocol: ajv.compile(loadSchema('protocol.schema.json')),
    view: ajv.compile(loadSchema('view.schema.json')),
    manifest: ajv.compile(loadSchema('manifest.schema.json')),
  };
}

function relative(file) {
  return path.relative(REPO_ROOT, file);
}

test('every tagged protocol example validates and carries the op named by its tag', () => {
  const validate = makeValidators().protocol;
  const { protocol } = collectExamples();
  assert.ok(protocol.length > 0, 'sdk/docs contains no tagged protocol examples');
  for (const { op, json, where } of protocol) {
    assert.equal(validate(json), true, `${where}: ${ajvErrors(validate)}`);
    assert.equal(json.op, op, `${where}: example decodes as "${json.op}", tag says "${op}"`);
  }
});

test('every message in a protocol flow validates', () => {
  const validate = makeValidators().protocol;
  const { flow } = collectExamples();
  assert.ok(flow.length > 0, 'sdk/docs contains no protocol flows');
  for (const { json, where } of flow) {
    assert.equal(validate(json), true, `${where}: ${ajvErrors(validate)}`);
  }
});

test('protocol.md documents exactly the ops of the protocol module, and flows go the documented way', () => {
  const { OPS } = require('../dist/protocol.js');
  const { protocol, flow } = collectExamples();
  const documented = new Set([...protocol.map(({ op }) => op), ...flow.map(({ json }) => json.op)]);
  assert.deepEqual([...documented].sort(), Object.keys(OPS).sort(),
    'protocol.md and src/protocol.ts list different ops');
  for (const { direction, json, where } of flow) {
    assert.equal(OPS[json.op], direction, `${where}: ${json.op} goes ${OPS[json.op] ?? 'nowhere'}`);
  }
});

test('binary frame examples start with the op byte named by their tag', () => {
  const { binary } = collectExamples();
  assert.ok(binary.length > 0, 'sdk/docs contains no binary frame examples');
  for (const { opByte, first, where } of binary) {
    assert.equal(first, opByte, `${where}: first byte is 0x${first}, tag says 0x${opByte}`);
  }
});

test('component tree examples validate against the view schema', () => {
  const validate = makeValidators().view;
  const { view } = collectExamples();
  for (const { json, where } of view) {
    assert.equal(validate(json), true, `${where}: ${ajvErrors(validate)}`);
  }
});

test('the protocol schema rejects misspelled and mistyped fields', () => {
  const validate = makeValidators().protocol;
  const rejected = [
    { op: 'displayStart', fps: 31 },
    { op: 'displayStartDenied', reason: 'noDevice' },
    { op: 'displayStarted', width: 480, height: 800, logicalWidth: 800, logicalHeight: 480, format: 'jpeg', maxFrameBytes: 524288 },
    { op: 'keyState', key: 4, pressed: true, sequence: 1, eventTimeMs: 1, generation: 1 },
    { op: 'keyState', key: 1, pressed: true, sequence: 1, eventTimeMs: 1, generation: 1, extra: 1 },
    { op: 'joystickState', sequence: 1, eventTimeMs: 1, generation: 1 },
    { op: 'displayView', tree: { type: 'stack' }, extra: true },
    { op: 'displayView', tree: { type: 'carousel' } },
    { op: 'ready', token: 'x' },
    { op: 'teleport' },
  ];
  for (const message of rejected) {
    assert.equal(validate(message), false, `expected to be rejected: ${JSON.stringify(message)}`);
  }
});

test('every manifest in the repository validates against the manifest schema', () => {
  const validate = makeValidators().manifest;
  const manifests = [
    ...expand('plugins/*/manifest.json'),
    ...expand('sdk/templates/*/manifest.json'),
    // The speech recognition examples sit next to folders that are not plugins, so they are named one by one.
    ...['openai-compatible', 'whisper-cpp'].map((name) => path.join(REPO_ROOT, 'Examples/speech-plugins', name, 'manifest.json')),
  ];
  assert.ok(manifests.length > 0, 'no manifests found');
  for (const file of manifests) {
    const json = JSON.parse(fs.readFileSync(file, 'utf8'));
    assert.equal(validate(json), true, `${relative(file)}: ${ajvErrors(validate)}`);
  }
});

test('manifest doc examples validate, invalid ones do not', () => {
  const validators = makeValidators();
  const { manifest, manifestInvalid } = collectExamples();
  for (const { json, where } of manifest) {
    assert.equal(validators.manifest(json), true, `${where}: ${ajvErrors(validators.manifest)}`);
  }
  for (const { json, where } of manifestInvalid) {
    assert.equal(validators.manifest(json), false, `${where}: expected the manifest schema to reject this example`);
  }
});

test('the manifest schema rejects manifests the host would reject', () => {
  const validate = makeValidators().manifest;
  const base = { id: 'com.example.demo', displayName: 'Demo', entry: 'main.js', version: '1.0.0' };
  const rejected = [
    { id: 'com.example.demo', entry: 'main.js', version: '1.0.0' },
    { ...base, id: 'com.example/demo' },
    { ...base, id: '' },
    { ...base, entry: '/usr/bin/main.js' },
    { ...base, entry: '../main.js' },
    { ...base, engine: { type: 'ruby' } },
    { ...base, engine: { type: 'node', version: 'v22' } },
    { ...base, engine: { type: 'node', version: '22.04' } },
    { ...base, page: { title: 'Demo' } },
    { ...base, config: [{ key: 'mode', title: 'Mode', type: 'choice' }] },
    { ...base, config: [{ key: 'count', title: 'Count', type: 'number', defaultValue: '3' }] },
    { ...base, config: [{ key: 'on', title: 'On', type: 'boolean', options: ['a'] }] },
    { ...base, kind: 'widget' },
    { ...base, kind: 'speech-recognition', page: { title: 'Demo', entry: 'page/index.html' } },
  ];
  const accepted = [
    base,
    { ...base, $schema: '../../../schemas/manifest.schema.json' },
    { ...base, engine: { type: 'node', version: '22.4' } },
    { ...base, config: [{ key: 'on', title: 'On', type: 'boolean', defaultValue: false }] },
    { ...base, kind: 'device' },
    { ...base, kind: 'speech-recognition' },
  ];
  for (const manifest of accepted) {
    assert.equal(validate(manifest), true, `expected to be accepted: ${JSON.stringify(manifest)}: ${ajvErrors(validate)}`);
  }
  for (const manifest of rejected) {
    assert.equal(validate(manifest), false, `expected to be rejected: ${JSON.stringify(manifest)}`);
  }
});

test('every plugin-* tag in sdk/docs is one the tooling knows', () => {
  const { unknownTags } = collectExamples();
  assert.deepEqual(unknownTags, []);
});

function expand(pattern) {
  const [directory, rest] = pattern.split('/*/');
  const root = path.join(REPO_ROOT, directory);
  if (!fs.existsSync(root)) return [];
  return fs.readdirSync(root, { withFileTypes: true })
    .filter((entry) => entry.isDirectory())
    .map((entry) => path.join(root, entry.name, rest))
    .filter((file) => fs.existsSync(file));
}

function ajvErrors(validate) {
  return (validate.errors ?? []).map((error) => `${error.instancePath} ${error.message}`).join('; ');
}
