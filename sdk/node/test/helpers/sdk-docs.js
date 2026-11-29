'use strict';
const fs = require('node:fs');
const path = require('node:path');

// helpers/ → test/ → node/ → sdk/
const SDK_ROOT = path.resolve(__dirname, '..', '..', '..');
const REPO_ROOT = path.resolve(SDK_ROOT, '..');
const DOCS_DIR = path.join(SDK_ROOT, 'docs');
const SCHEMAS_DIR = path.join(SDK_ROOT, 'schemas');

const FENCE = /^```([^\n]*)\n([\s\S]*?)^```[ \t]*$/gm;

function lineOf(text, index) {
  return text.slice(0, index).split('\n').length;
}

function markdownFiles() {
  return fs.readdirSync(DOCS_DIR).filter((name) => name.endsWith('.md')).sort()
    .map((name) => path.join(DOCS_DIR, name));
}

/** Every fenced code block in sdk/docs: { file, line, language, tag, body }. */
function fencedBlocks() {
  const blocks = [];
  for (const file of markdownFiles()) {
    const text = fs.readFileSync(file, 'utf8');
    for (const match of text.matchAll(FENCE)) {
      const info = match[1] ?? '';
      const body = match[2] ?? '';
      const [language, tag] = info.trim().split(/\s+/);
      blocks.push({ file, line: lineOf(text, match.index), language, tag, body });
    }
  }
  return blocks;
}

function parseJSON(text, where) {
  try {
    return JSON.parse(text);
  } catch (error) {
    throw new Error(`${where}: example is not valid JSON (${error.message})`);
  }
}

/**
 * Tagged examples gathered from every page in sdk/docs.
 *
 * Tags live in the fence info string after the language:
 *   json plugin-link:<op>        one protocol message that must decode as <op>
 *   text plugin-link-flow        one message per line, prefixed "-> " (plugin to host) or "<- "
 *   text plugin-link-binary:XX   hex bytes of a binary frame; XX is the op byte
 *   json plugin-manifest         a manifest the host must accept
 *   json plugin-manifest-invalid a manifest the host must reject
 *   json plugin-view             a component tree
 */
function collectExamples() {
  const protocol = [];
  const flow = [];
  const binary = [];
  const manifest = [];
  const manifestInvalid = [];
  const view = [];
  const unknownTags = [];
  for (const block of fencedBlocks()) {
    const { tag, body, file, line } = block;
    const where = `${path.relative(REPO_ROOT, file)}:${line}`;
    if (tag === undefined || !tag.startsWith('plugin-')) continue;
    const [kind, argument] = tag.split(/:(.+)/);
    switch (kind) {
      case 'plugin-link': {
        const json = parseJSON(body, where);
        protocol.push({ op: argument, json, where });
        break;
      }
      case 'plugin-link-flow': {
        body.split('\n').forEach((text, offset) => {
          if (text.startsWith('-> ')) {
            flow.push({ direction: 'plugin-to-host', json: parseJSON(text.slice(3), `${where}:${offset + 1}`), where });
          } else if (text.startsWith('<- ')) {
            flow.push({ direction: 'host-to-plugin', json: parseJSON(text.slice(3), `${where}:${offset + 1}`), where });
          }
        });
        break;
      }
      case 'plugin-link-binary': {
        const first = body.trim().split(/\s+/)[0].toLowerCase();
        binary.push({ opByte: argument.toLowerCase(), first, where });
        break;
      }
      case 'plugin-manifest':
        manifest.push({ json: parseJSON(body, where), where });
        break;
      case 'plugin-manifest-invalid':
        manifestInvalid.push({ json: parseJSON(body, where), where });
        break;
      case 'plugin-view':
        view.push({ json: parseJSON(body, where), where });
        break;
      default:
        unknownTags.push({ tag, where });
    }
  }
  return { protocol, flow, binary, manifest, manifestInvalid, view, unknownTags };
}

function loadSchema(name) {
  return JSON.parse(fs.readFileSync(path.join(SCHEMAS_DIR, name), 'utf8'));
}

module.exports = {
  REPO_ROOT,
  SDK_ROOT,
  DOCS_DIR,
  SCHEMAS_DIR,
  fencedBlocks,
  collectExamples,
  loadSchema,
};
