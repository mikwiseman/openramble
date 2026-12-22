// serve.mjs [PORT] - gives out web/ramble/dist the way a real server has to, and
// any-browser.html, which prints here what it finds.

import { createReadStream, statSync } from "node:fs";
import { createServer } from "node:http";
import { extname, join, normalize } from "node:path";
import { Transform } from "node:stream";
import { fileURLToPath } from "node:url";

const DIST = fileURLToPath(new URL("../dist/", import.meta.url));
const TESTS = fileURLToPath(new URL("./", import.meta.url));
const TYPES = {
  ".html": "text/html; charset=utf-8", ".css": "text/css", ".js": "text/javascript", ".mjs": "text/javascript",
  ".json": "application/json", ".svg": "image/svg+xml", ".wasm": "application/wasm", ".woff2": "font/woff2",
};

/**
 * Gives out a file in parts, as Hugging Face does, and drops every connection
 * after `patience` bytes. With `damaged` every byte is another one. Whoever
 * goes on from somewhere waits for `held`.
 */
async function parts(file, { patience, damaged, held }, request, answer) {
  const { size } = statSync(file);
  const from = Number(/^bytes=(\d+)-$/.exec(request.headers.range ?? "")?.[1] ?? 0);
  if (from) await held;
  answer.writeHead(from ? 206 : 200, {
    "Access-Control-Allow-Origin": "*",
    "Content-Length": size - from,
    ...(from && { "Content-Range": `bytes ${from}-${size - 1}/${size}` }),
  });
  createReadStream(file, { start: from, end: Math.min(size, from + patience) - 1 })
    .on("end", () => { if (from + patience < size) setTimeout(() => answer.destroy(), 50); })
    .pipe(new Transform({ transform: (part, _, on) => on(null, damaged ? part.map((byte) => byte ^ 1) : part) }))
    .pipe(answer, { end: from + patience >= size });
}

/**
 * Serves the page on `port`, or on any free one. `voice` is a model for the
 * tests. A test that wants a file to be missing sets `manner.instead`, which
 * may answer for the server and then says true.
 */
export function serve(port = 0, { voice, patience = Infinity } = {}) {
  const manner = { asked: [], patience, damaged: false };
  const server = createServer((request, answer) => {
    if (request.method === "OPTIONS") {
      return answer.writeHead(204, { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "range" }).end();
    }
    const path = normalize(decodeURIComponent(new URL(request.url, "http://localhost").pathname));
    if (voice && path === "/voice.gguf") {
      manner.asked.push(request.headers.range ?? "all");
      return parts(voice, manner, request, answer);
    }
    if (path === "/report" && request.method === "POST") {
      request.pipe(process.stdout, { end: false });
      return request.on("end", () => answer.writeHead(204).end(() => console.log()));
    }
    if (manner.instead?.(path, answer)) return;
    const own = path === "/any-browser.html" || path === "/inaugural.wav";
    const file = join(own ? TESTS : DIST, path.endsWith("/") ? `${path}index.html` : path);
    const found = statSync(file, { throwIfNoEntry: false });
    if (!found?.isFile()) return answer.writeHead(404).end();
    answer.writeHead(200, {
      "Content-Type": TYPES[extname(file)] ?? "application/octet-stream",
      "Content-Length": found.size,
      "Cross-Origin-Opener-Policy": "same-origin",
      "Cross-Origin-Embedder-Policy": "require-corp",
      "Cache-Control": "no-store",
    });
    createReadStream(file).pipe(answer);
  });
  return new Promise((done) => server.listen(port, "127.0.0.1", () => done(Object.assign(server, { manner }))));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const server = await serve(Number(process.argv[2] ?? 8380));
  console.log(`http://localhost:${server.address().port}/`);
}
