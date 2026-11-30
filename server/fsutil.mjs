// Tiện ích hệ thống file — CHỈ đọc metadata (tên, kích thước, thời gian sửa).
// Không bao giờ mở/đọc nội dung file.
import { execFile } from 'node:child_process';
import { realpathSync } from 'node:fs';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';

export const HOME = os.homedir();
/** Thư mục tạm của người dùng ($TMPDIR, /var/folders/…/T), đã bỏ symlink /var → /private/var. */
export const TMP = realpathSync(os.tmpdir());

/** Thay $HOME bằng ~ để hiển thị gọn. */
export const tildify = (p) => (p === HOME ? '~' : p.startsWith(HOME + '/') ? '~' + p.slice(HOME.length) : p);

export const home = (...parts) => path.join(HOME, ...parts);

/** Lỗi do macOS chặn quyền (TCC / sandbox) — các thư mục này bị bỏ qua. */
export const isPermissionError = (err) => err && ['EPERM', 'EACCES'].includes(err.code);

/** lstat an toàn: trả về null nếu không tồn tại / không có quyền. */
export async function lstatSafe(p) {
  try {
    return await fs.lstat(p);
  } catch {
    return null;
  }
}

export async function isDir(p) {
  const st = await lstatSafe(p);
  return !!st && st.isDirectory() && !st.isSymbolicLink();
}

/** Kiểm tra sự tồn tại của file đánh dấu (vd package.json) — không đọc nội dung. */
export async function exists(p) {
  try {
    await fs.access(p);
    return true;
  } catch {
    return false;
  }
}

export async function anyExists(dir, names) {
  for (const n of names) if (await exists(path.join(dir, n))) return n;
  return null;
}

/** Danh sách mục con (chỉ tên + loại). Ném lỗi để caller phân biệt lỗi quyền. */
export async function listDir(p) {
  return fs.readdir(p, { withFileTypes: true });
}

export async function listSubdirs(p) {
  try {
    const entries = await listDir(p);
    return entries.filter((e) => e.isDirectory() && !e.isSymbolicLink()).map((e) => path.join(p, e.name));
  } catch {
    return [];
  }
}

function run(cmd, args, { timeout = 120000, cwd } = {}) {
  return new Promise((resolve) => {
    execFile(cmd, args, { timeout, cwd, maxBuffer: 16 * 1024 * 1024, env: process.env }, (err, stdout, stderr) => {
      resolve({ ok: !err, code: err?.code ?? 0, stdout: String(stdout), stderr: String(stderr) });
    });
  });
}

/**
 * Dung lượng thật trên đĩa của một thư mục, dùng `du -skx`:
 *  - chỉ đọc metadata (stat), không đọc nội dung
 *  - -x: không vượt sang ổ đĩa / volume khác (bỏ qua ổ ngoài)
 *  - hard link chỉ tính một lần
 */
export async function diskUsage(p) {
  const r = await run('/usr/bin/du', ['-skx', p], { timeout: 10 * 60 * 1000 });
  const kb = parseInt(r.stdout.trim().split(/\s+/)[0], 10);
  return Number.isFinite(kb) ? kb * 1024 : 0;
}

/** Giới hạn số tác vụ song song. */
export function limiter(max) {
  let active = 0;
  const queue = [];
  const next = () => {
    if (active >= max || !queue.length) return;
    active++;
    const { fn, resolve, reject } = queue.shift();
    fn().then(resolve, reject).finally(() => {
      active--;
      next();
    });
  };
  return (fn) =>
    new Promise((resolve, reject) => {
      queue.push({ fn, resolve, reject });
      next();
    });
}

const cmdCache = new Map();
/** Đường dẫn tuyệt đối của một công cụ CLI, hoặc null nếu chưa cài. */
export async function which(cmd) {
  if (cmdCache.has(cmd)) return cmdCache.get(cmd);
  const extra = ['/opt/homebrew/bin', '/usr/local/bin', home('.cargo/bin'), home('go/bin'), home('.bun/bin')];
  const PATH = [...(process.env.PATH || '').split(':'), ...extra].join(':');
  const r = await new Promise((resolve) =>
    execFile('/bin/sh', ['-c', `command -v ${cmd}`], { env: { ...process.env, PATH } }, (err, out) =>
      resolve(err ? null : String(out).trim() || null),
    ),
  );
  cmdCache.set(cmd, r);
  return r;
}

/** Chạy một lệnh CLI để lấy thông tin (vd `brew leaves`) — không ghi/xóa gì. */
export async function capture(cmd, args, opts) {
  const bin = await which(cmd);
  if (!bin) return null;
  const r = await run(bin, args, opts);
  return r.ok ? r.stdout : null;
}
