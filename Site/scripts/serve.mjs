#!/usr/bin/env node
// Serves dist/ on localhost for a look at the built site. No dependencies.
// Usage: node scripts/serve.mjs [port]   (default 4173)

import { createServer } from 'node:http';
import { readFile, stat } from 'node:fs/promises';
import { dirname, extname, join, normalize, resolve as resolvePath } from 'node:path';
import { fileURLToPath } from 'node:url';

const dist = resolvePath(process.env.SITE_DIST || join(dirname(fileURLToPath(import.meta.url)), '..', 'dist'));
const port = Number(process.argv[2] || process.env.PORT || 4173);

const types = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.txt': 'text/plain; charset=utf-8',
};

const resolve = async (pathname) => {
  const safe = normalize(decodeURIComponent(pathname)).replace(/^(\.\.[/\\])+/, '');
  let target = join(dist, safe);
  if (!target.startsWith(dist)) return null;
  try {
    if ((await stat(target)).isDirectory()) target = join(target, 'index.html');
    await stat(target);
    return target;
  } catch {
    return null;
  }
};

createServer(async (request, response) => {
  const { pathname } = new URL(request.url, 'http://localhost');
  const found = await resolve(pathname);
  const target = found ?? join(dist, '404.html');
  try {
    const body = await readFile(target);
    response.writeHead(found ? 200 : 404, {
      'Content-Type': types[extname(target)] ?? 'application/octet-stream',
      'Cache-Control': 'no-store',
    });
    response.end(body);
  } catch {
    response.writeHead(500).end('Run "node build.mjs" first.');
  }
}).listen(port, '127.0.0.1', () => {
  console.log(`Serving dist/ at http://127.0.0.1:${port}`);
});
