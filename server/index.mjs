// Máy chủ cục bộ của Deep Clean — chỉ lắng nghe trên 127.0.0.1.
import { spawn } from 'node:child_process';
import { createReadStream, createWriteStream } from 'node:fs';
import fs from 'node:fs/promises';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { HOME, exists } from './fsutil.mjs';
import { historySummary, loadLatest, recordScan } from './history.mjs';
import { scan } from './scanner.mjs';
import { buildScript, saveScript, scriptPath } from './scripts.mjs';

const PORT = Number(process.env.PORT || 4377);
const HOST = '127.0.0.1';
const WEB_DIST = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', 'web', 'dist');

const state = { scanning: false, progress: null, error: null, running: null };
const clients = new Set();

function broadcast(event, data) {
  const msg = `event: ${event}\ndata: ${JSON.stringify(data)}\n\n`;
  for (const res of clients) res.write(msg);
}

const json = (res, code, data) => {
  res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' });
  res.end(JSON.stringify(data));
};

async function body(req) {
  const chunks = [];
  for await (const c of req) chunks.push(c);
  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
  } catch {
    return {};
  }
}

async function startScan({ deep = false } = {}) {
  if (state.scanning) return false;
  state.scanning = true;
  state.error = null;
  state.progress = { phase: 'starting' };
  broadcast('scan-start', {});
  scan({
    deep,
    onProgress: (p) => {
      state.progress = p;
      broadcast('scan-progress', p);
    },
  })
    .then(recordScan)
    .then((result) => broadcast('scan-done', { id: result.id }))
    .catch((err) => {
      state.error = String(err?.stack || err);
      broadcast('scan-error', { error: state.error });
    })
    .finally(() => {
      state.scanning = false;
      state.progress = null;
    });
  return true;
}

const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.woff2': 'font/woff2', '.json': 'application/json' };

async function serveStatic(req, res) {
  const url = new URL(req.url, 'http://x');
  let file = path.normalize(path.join(WEB_DIST, decodeURIComponent(url.pathname)));
  if (!file.startsWith(WEB_DIST)) return json(res, 403, { error: 'forbidden' });
  if (!(await exists(file)) || (await fs.stat(file)).isDirectory()) file = path.join(WEB_DIST, 'index.html');
  if (!(await exists(file))) {
    res.writeHead(500, { 'Content-Type': 'text/plain; charset=utf-8' });
    return res.end('Chưa build giao diện. Chạy: npm run setup');
  }
  res.writeHead(200, { 'Content-Type': MIME[path.extname(file)] || 'application/octet-stream' });
  createReadStream(file).pipe(res);
}

const server = http.createServer(async (req, res) => {
  // Chặn DNS-rebinding / request từ trang web khác.
  const hostOk = /^(127\.0\.0\.1|localhost)(:\d+)?$/.test(req.headers.host || '');
  const origin = req.headers.origin;
  const originOk = !origin || /^http:\/\/(127\.0\.0\.1|localhost)(:\d+)?$/.test(origin);
  if (!hostOk || !originOk) return json(res, 403, { error: 'forbidden' });

  const url = new URL(req.url, 'http://x');
  const route = `${req.method} ${url.pathname}`;
  try {
    switch (route) {
      case 'GET /api/state': {
        const latest = await loadLatest();
        return json(res, 200, { scanning: state.scanning, progress: state.progress, error: state.error, running: state.running, latest, history: await historySummary(), home: HOME });
      }
      case 'GET /api/events': {
        res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store', Connection: 'keep-alive' });
        res.write(': ok\n\n');
        clients.add(res);
        const ping = setInterval(() => res.write(': ping\n\n'), 20000);
        req.on('close', () => {
          clearInterval(ping);
          clients.delete(res);
        });
        return;
      }
      case 'POST /api/scan': {
        const { deep = false } = await body(req);
        const started = await startScan({ deep: deep === true });
        return json(res, started ? 202 : 409, { started });
      }
      case 'POST /api/script': {
        const { keys = [] } = await body(req);
        const latest = await loadLatest();
        if (!latest) return json(res, 400, { error: 'Chưa có kết quả quét' });
        const wanted = new Set(keys);
        const items = latest.items.filter((i) => wanted.has(i.key));
        if (!items.length) return json(res, 400, { error: 'Chưa chọn mục nào' });
        const script = buildScript(items);
        if (!script.stepCount) return json(res, 400, { error: 'Các mục đã chọn không có lệnh dọn dẹp tự động' });
        const saved = await saveScript(script);
        return json(res, 200, { ...saved, content: script.content, itemCount: script.itemCount, stepCount: script.stepCount, totalBytes: script.totalBytes });
      }
      case 'POST /api/run': {
        // Chỉ chạy khi người dùng bấm "Dọn dẹp" và xác nhận trong app.
        const { id, confirm } = await body(req);
        if (confirm !== 'RUN_CLEANUP') return json(res, 400, { error: 'Thiếu xác nhận' });
        if (state.running) return json(res, 409, { error: 'Đang chạy một script khác' });
        if (state.scanning) return json(res, 409, { error: 'Đang quét, hãy đợi quét xong' });
        const file = scriptPath(String(id));
        if (!(await exists(file))) return json(res, 404, { error: 'Không tìm thấy script' });
        state.running = id;
        res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
        const log = createWriteStream(file.replace(/\.sh$/, '.log'));
        const child = spawn('/bin/bash', [file], { cwd: HOME, stdio: ['ignore', 'pipe', 'pipe'], env: process.env });
        const out = (c) => {
          res.write(c);
          log.write(c);
        };
        child.stdout.on('data', out);
        child.stderr.on('data', out);
        child.on('close', (code) => {
          state.running = null;
          out(`\n__EXIT__ ${code}\n`);
          log.end();
          res.end();
          broadcast('run-done', { id, code });
        });
        return;
      }
      case 'POST /api/reveal': {
        const { key } = await body(req);
        const latest = await loadLatest();
        const item = latest?.items.find((i) => i.key === key);
        if (!item) return json(res, 404, { error: 'not found' });
        spawn('/usr/bin/open', ['-R', item.path], { stdio: 'ignore' });
        return json(res, 200, { ok: true });
      }
      default:
        if (req.method === 'GET' && !url.pathname.startsWith('/api/')) return serveStatic(req, res);
        return json(res, 404, { error: 'not found' });
    }
  } catch (err) {
    if (!res.headersSent) json(res, 500, { error: String(err?.message || err) });
  }
});

server.listen(PORT, HOST, () => {
  const url = `http://localhost:${PORT}`;
  console.log(`Deep Clean đang chạy tại ${url}`);
  if (process.argv.includes('--open')) spawn('/usr/bin/open', [url], { stdio: 'ignore' });
});
