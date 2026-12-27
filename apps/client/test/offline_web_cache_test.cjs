// Pure worker tests. No browser, HTTP server or network requests.
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {createHash, webcrypto} = require('node:crypto');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(require.resolve('../web/atermius-sw.js'), 'utf8');
const scope = 'https://example.test/app/';
const digest = s => createHash('sha256').update(s).digest('hex');

function worker() {
  const entries = new Map();
  const cache = {
    match: async key => entries.get(key)?.clone(),
    put: async (key, value) => entries.set(key, value),
  };
  const context = vm.createContext({
    URL, Response, Headers, TextEncoder, crypto: webcrypto,
    self: {registration: {scope}, navigator: {onLine: false}, addEventListener() {}},
    caches: {open: async () => cache, has: async () => true},
  });
  vm.runInContext(source, context);
  return {context, entries};
}

test('offline navigation uses the verified original page and immutable assets', async () => {
  const {context, entries} = worker();
  const html = '<script src="flutter_bootstrap.123.js"></script>';
  const files = {
    'index.html': digest(html),
    'manifest.json': digest('theme'),
    'manifest.123.json': digest('theme'),
    'main.dart.js': digest('main'),
    'main.dart.123.js': digest('main'),
    'flutter_bootstrap.js': digest('stable'),
    'flutter_bootstrap.123.js': digest('versioned'),
    'assets/font': digest('font'),
    'builds/123/assets/font': digest('font'),
    'canvaskit/canvaskit.wasm': digest('renderer'),
    'canvaskit/chromium/canvaskit.js': digest('chromium'),
    'api/v1/instance': digest('never'),
  };
  context.versionedManifest = async () =>
    ({version: 1, build_id: '123', files, index_html: html});
  const downloads = [];
  context.fetchVerified = async (_, path) => {
    downloads.push(path);
    return {stored: true};
  };
  await context.prepare('123', () => {});
  assert.deepEqual(downloads.sort(), [
    'builds/123/assets/font', 'canvaskit/canvaskit.wasm',
    'canvaskit/chromium/canvaskit.js', 'flutter_bootstrap.123.js', 'main.dart.123.js',
    'manifest.123.json',
  ]);
  await context.writeState({active: '123'});
  const page = await context.serve({}, {mode: 'navigate'}, 'hosts');
  assert.equal(page.headers.get('content-type'), 'text/html; charset=utf-8');
  assert.equal(await page.text(), html);
  assert.equal(entries.has(scope + 'api/v1/instance'), false);
});

test('a mismatched page never gets a complete marker', async () => {
  const {context, entries} = worker();
  context.versionedManifest = async () => ({
    version: 1, build_id: '123', index_html: 'changed',
    files: {'index.html': digest('original')},
  });
  await assert.rejects(context.prepare('123', () => {}), /index digest/);
  assert.equal(entries.size, 0);
});
