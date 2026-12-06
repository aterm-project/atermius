import { watch } from 'node:fs';
import { createServer } from 'node:http';
import { fileURLToPath } from 'node:url';
import sirv from 'sirv';
import { base, basePath } from '../astro.config.mjs';
import { buildSite } from './build.mjs';

const development = process.argv.includes('--watch');
const host = process.env.HOST ?? '127.0.0.1';
const port = Number(process.env.PORT ?? 4321);
const dist = fileURLToPath(new URL('../dist', import.meta.url));
if (development) await buildSite();
const serve = sirv(dist, { dev: development });
const server = createServer((request, response) => {
  const url = new URL(request.url, 'http://localhost');
  if (base !== '/' && (url.pathname === '/' || url.pathname === base)) {
    response.writeHead(308, { Location: basePath + url.search });
    response.end();
    return;
  }
  if (!url.pathname.startsWith(basePath)) {
    response.writeHead(404).end('Page not found');
    return;
  }
  request.url = '/' + url.pathname.slice(basePath.length) + url.search;
  serve(request, response, () => response.writeHead(404).end('Page not found'));
});
server.listen(port, host, () => {
  const address = host.includes(':') ? `[${host}]` : host;
  console.log(`http://${address}:${server.address().port}${basePath}`);
});

if (development) {
  let pending;
  let buildQueue = Promise.resolve();
  for (const directory of ['../src', '../public']) {
    watch(new URL(directory, import.meta.url), { recursive: true }, () => {
      clearTimeout(pending);
      pending = setTimeout(() => {
        buildQueue = buildQueue.then(() => buildSite()).catch(console.error);
      }, 120);
    });
  }
}
