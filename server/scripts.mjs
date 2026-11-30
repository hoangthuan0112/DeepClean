// Tạo script dọn dẹp từ các mục người dùng đã chọn. Script chỉ được GHI ra file,
// không chạy — việc chạy chỉ xảy ra khi người dùng bấm "Dọn dẹp" (xem runner.mjs).
import fs from 'node:fs/promises';
import path from 'node:path';
import { HOME, TMP, tildify } from './fsutil.mjs';
import { DATA_DIR } from './history.mjs';
import { q } from './shell.mjs';

export const SCRIPTS_DIR = path.join(DATA_DIR, 'scripts');

export const formatBytes = (b) => {
  if (b < 1024) return `${b} B`;
  const u = ['KB', 'MB', 'GB', 'TB'];
  let i = -1;
  do {
    b /= 1024;
    i++;
  } while (b >= 1024 && i < u.length - 1);
  return `${b.toFixed(b >= 100 ? 0 : 1)} ${u[i]}`;
};

// Dọn dự án trước, gói đã cài sau, cache toàn cục cuối cùng (để `pnpm store prune`
// / `brew cleanup` dọn được cả phần vừa được giải phóng).
const ORDER = { project: 0, installed: 1, global: 2 };
const LAST = new Set(['pnpm-store', 'project-pnpm-store', 'brew-cache']);
const rank = (i) => (LAST.has(i.ruleId) ? 10 : ORDER[i.scope] ?? 5);

export function selectable(item) {
  const kind = item.clean?.kind;
  if (kind === 'official') return true;
  if (kind === 'manual') return item.path.startsWith(HOME + '/') || item.path.startsWith(TMP + '/');
  return false; // 'guide' / 'unavailable': chỉ hiển thị hướng dẫn
}

export function buildScript(items, { createdAt = new Date() } = {}) {
  const runnable = items.filter(selectable).sort((a, b) => rank(a) - rank(b) || b.sizeBytes - a.sizeBytes);
  // Nhiều mục có thể chung một lệnh (vd `flutter clean` dọn cả build/ và .dart_tool/).
  const steps = [];
  const seen = new Map();
  for (const item of runnable) {
    const sig = `${item.clean.kind}|${item.clean.cwd || ''}|${item.clean.cmd}`;
    if (seen.has(sig)) {
      seen.get(sig).items.push(item);
      continue;
    }
    const step = { clean: item.clean, items: [item] };
    seen.set(sig, step);
    steps.push(step);
  }
  const total = runnable.reduce((s, i) => s + i.sizeBytes, 0);

  const L = [];
  L.push('#!/bin/bash');
  L.push('# ==================================================================');
  L.push('# Deep Clean — script dọn dẹp');
  L.push(`# Tạo lúc     : ${createdAt.toLocaleString('vi-VN')}`);
  L.push(`# Số mục      : ${runnable.length} (${steps.length} bước)`);
  L.push(`# Ước tính    : ${formatBytes(total)}`);
  L.push('# Script này KHÔNG tự chạy. Nó chỉ chạy khi bạn bấm "Dọn dẹp" trong app,');
  L.push('# hoặc khi bạn tự chạy: bash <đường-dẫn-file-này>');
  L.push('# Ưu tiên lệnh clean chính thức của từng công cụ; chỉ xóa thư mục khi');
  L.push('# công cụ không có lệnh clean (ghi chú "[xóa thư mục]").');
  L.push('# ==================================================================');
  L.push('set -u -o pipefail');
  L.push('export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$HOME/.pyenv/shims:$HOME/.cargo/bin:$HOME/go/bin:$HOME/.bun/bin:$PATH"');
  L.push('export HOMEBREW_NO_AUTO_UPDATE=1 CI=1');
  L.push(`TOTAL=${steps.length}; OK=0; FAIL=0; SKIP=0`);
  L.push(`step() { printf '\\n▶ [%s/%s] %s\\n' "$1" "$TOTAL" "$2"; }`);
  L.push('ok()   { OK=$((OK+1)); echo "  ✓ Xong"; }');
  L.push('fail() { FAIL=$((FAIL+1)); echo "  ✗ Lỗi (mã $1)"; }');
  L.push('skip() { SKIP=$((SKIP+1)); echo "  – Bỏ qua: $1"; }');
  L.push('# Chỉ xóa bên trong thư mục home hoặc $TMPDIR của người dùng, không bao giờ xóa chính thư mục gốc.');
  L.push(`CLEAN_TMP=${q(TMP)}`);
  L.push('safe_rm() {');
  L.push('  case "$1" in "$HOME"/?*|"$CLEAN_TMP"/?*) ;; *) echo "  ! Từ chối xóa ngoài home/\$TMPDIR: $1"; return 1 ;; esac');
  L.push('  [ ! -L "$1" ] || { echo "  ! Từ chối symlink: $1"; return 1; }');
  L.push('  local parent real_parent');
  L.push('  parent=$(/usr/bin/dirname -- "$1") || return 1');
  L.push('  real_parent=$(cd -P -- "$parent" && pwd -P) || return 1');
  L.push('  [ "$parent" = "$real_parent" ] || { echo "  ! Đường dẫn chứa symlink: $1"; return 1; }');
  L.push('  /bin/rm -rf -- "$1"');
  L.push('}');

  steps.forEach((step, idx) => {
    const n = idx + 1;
    const { clean, items: its } = step;
    const size = formatBytes(its.reduce((s, i) => s + i.sizeBytes, 0));
    const label = its.length === 1 ? `${its[0].title} · ${tildify(its[0].path)}` : `${its[0].title} · ${its.length} mục`;
    L.push('');
    L.push(`# ---- ${n}. ${label} (${size})`);
    for (const i of its) L.push(`#      ${tildify(i.path)}`);
    L.push(`step ${n} ${q(`${label} — ${size}${clean.kind === 'manual' ? ' [xóa thư mục]' : ''}`)}`);
    const existCheck = its.map((i) => `[ -e ${q(i.path)} ]`).join(' || ');
    L.push(`if ! { ${existCheck}; }; then`);
    L.push(`  skip 'không còn tồn tại'`);
    if (clean.kind === 'manual') {
      if (clean.prelude) L.push(`else\n  ${clean.prelude} >/dev/null 2>&1 || true`);
      else L.push('else');
      for (const i of its) L.push(`  echo ${q(`  $ rm -rf ${tildify(i.path)}`)}`);
      L.push(`  if ${its.map((i) => `safe_rm ${q(i.path)}`).join(' && ')}; then ok; else fail $?; fi`);
    } else {
      L.push('else');
      const shown = clean.cwd ? `cd ${tildify(clean.cwd)} && ${clean.cmd}` : clean.cmd;
      L.push(`  echo ${q(`  $ ${shown}`)}`);
      const body = clean.cwd ? `cd ${q(clean.cwd)} && ${clean.cmd}` : clean.cmd;
      L.push(`  if ( ${body} ) </dev/null 2>&1 | sed 's/^/    /'; then ok; else fail $?; fi`);
    }
    L.push('fi');
  });

  L.push('');
  L.push(`printf '\\n==== Hoàn tất: %s thành công, %s lỗi, %s bỏ qua ====\\n' "$OK" "$FAIL" "$SKIP"`);
  L.push('[ "$FAIL" -eq 0 ]');
  return { content: L.join('\n') + '\n', itemCount: runnable.length, stepCount: steps.length, totalBytes: total, itemKeys: runnable.map((i) => i.key) };
}

export async function saveScript(script) {
  await fs.mkdir(SCRIPTS_DIR, { recursive: true, mode: 0o700 });
  const stamp = new Date().toISOString().replace(/[:T]/g, '-').replace(/\..+/, '');
  const id = `cleanup-${stamp}`;
  const file = path.join(SCRIPTS_DIR, `${id}.sh`);
  await fs.writeFile(file, script.content, { mode: 0o600 }); // chỉ chủ sở hữu đọc/ghi, không cấp quyền thực thi
  await fs.writeFile(path.join(SCRIPTS_DIR, `${id}.json`), JSON.stringify({ id, itemKeys: script.itemKeys, totalBytes: script.totalBytes }, null, 2), { mode: 0o600 });
  return { id, file, displayFile: tildify(file) };
}

export const scriptPath = (id) => {
  if (!/^cleanup-[0-9-]+$/.test(id)) throw new Error('script id không hợp lệ');
  return path.join(SCRIPTS_DIR, `${id}.sh`);
};
