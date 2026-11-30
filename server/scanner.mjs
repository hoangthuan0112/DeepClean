// Bộ quét: chỉ dùng readdir / lstat / access / du — không đọc nội dung file nào.
import crypto from 'node:crypto';
import path from 'node:path';
import {
  HOME,
  anyExists,
  capture,
  diskUsage,
  exists,
  home,
  isDir,
  isPermissionError,
  limiter,
  listDir,
  listSubdirs,
  lstatSafe,
  tildify,
  which,
} from './fsutil.mjs';
import {
  GLOBAL_RULES,
  NEVER_DESCEND,
  NEVER_DESCEND_NAMES,
  NEVER_DESCEND_SUFFIX,
  PROJECT_DIR_NAMES,
  PROJECT_RULES,
  SKIPPED_BY_POLICY,
} from './rules.mjs';
import { q } from './shell.mjs';

const MAX_DEPTH = 14;
const MIN_BYTES = 1024 * 1024; // lưu mọi mục ≥ 1 MB; UI tự lọc theo ngưỡng
const DYNAMIC_MIN_BYTES = 30 * 1024 * 1024;

const keyOf = (ruleId, p) => `${ruleId}|${p}`;
const idOf = (key) => crypto.createHash('sha1').update(key).digest('hex').slice(0, 12);

/** Chọn cách dọn: lệnh chính thức nếu công cụ có sẵn, ngược lại xóa thư mục (nếu được phép). */
async function resolveClean(rule, p, projectDir) {
  const o = rule.official;
  if (o) {
    if (o.requires && (await which(o.requires))) {
      return { kind: 'official', cmd: o.cmd(p), cwd: projectDir || null, requires: o.requires };
    }
    if (o.local && projectDir && (await exists(path.join(projectDir, 'node_modules', '.bin', o.local)))) {
      return { kind: 'official', cmd: o.cmd(p), cwd: projectDir };
    }
    if (o.projectFile && projectDir && (await exists(path.join(projectDir, o.projectFile)))) {
      return { kind: 'official', cmd: o.cmd(p), cwd: projectDir };
    }
  }
  if (rule.manualAllowed === false) {
    if (rule.guide) return { kind: 'guide', cmd: rule.guide };
    const tool = o?.requires || rule.tool;
    return { kind: 'unavailable', note: `Cần cài \`${tool}\` để dọn bằng lệnh chính thức — không tự xóa thư mục này.` };
  }
  return { kind: 'manual', cmd: `rm -rf -- ${q(p)}`, prelude: rule.prelude || null };
}

/**
 * Đường dẫn động của quy tắc có `subdirsOf`: thư mục con khớp `subdirPrefix` và `subdirPattern` (regex); với `subdirVersion`
 * chỉ lấy bản số lớn nhất ('latest') hoặc các bản còn lại ('older'); `subdirInner` trỏ vào bên trong.
 */
async function subdirPaths(rule) {
  if (!rule.subdirsOf) return [];
  const prefix = rule.subdirPrefix ?? '';
  const pattern = rule.subdirPattern ? new RegExp(rule.subdirPattern) : null;
  let dirs = (await listSubdirs(rule.subdirsOf)).filter((p) => path.basename(p).startsWith(prefix) && (!pattern || pattern.test(path.basename(p))));
  if (rule.subdirVersion) {
    const version = (p) => Number(path.basename(p).slice(prefix.length));
    dirs = dirs.filter((p) => /^\d+$/.test(path.basename(p).slice(prefix.length)));
    const latest = Math.max(...dirs.map(version));
    dirs = dirs.filter((p) => (version(p) === latest) === (rule.subdirVersion === 'latest'));
  }
  return rule.subdirInner ? dirs.flatMap((d) => rule.subdirInner.map((name) => path.join(d, name))) : dirs;
}

export async function scan({ onProgress = () => {}, signal, deep = false } = {}) {
  const startedAt = new Date().toISOString();
  const candidates = new Map(); // key -> partial item
  const skipped = SKIPPED_BY_POLICY.map((s) => ({ ...s, path: tildify(s.path), kind: 'policy' }));
  let dirsVisited = 0;
  const progress = (phase, extra = {}) => onProgress({ phase, dirsVisited, found: candidates.size, ...extra });

  const add = (item) => {
    const key = keyOf(item.ruleId, item.path);
    if (!candidates.has(key)) candidates.set(key, { ...item, key, id: idOf(key) });
  };

  /* ---------- 1. Cache toàn cục ---------- */
  progress('global', { current: '~/Library/Caches, ~/.npm, ~/.cache …' });
  for (const rule of GLOBAL_RULES) {
    if (rule.deep && !deep) continue;
    for (const p of [...rule.paths, ...(await subdirPaths(rule))]) {
      if (!(await isDir(p))) continue;
      add({
        ruleId: rule.id,
        title: rule.title,
        tool: rule.tool,
        path: p,
        scope: 'global',
        category: rule.category,
        impact: rule.impact,
        clean: await resolveClean(rule, p, null),
      });
    }
  }

  /* ---------- 2. Gói/phiên bản cài qua terminal ---------- */
  progress('installed', { current: 'nvm, npm -g, Homebrew, Xcode DeviceSupport …' });
  await collectInstalled(add);

  /* ---------- 3. Duyệt dự án ---------- */
  const readLimit = limiter(24);
  const neverDescend = new Set(NEVER_DESCEND);

  async function evaluate(dirPath, parent) {
    const name = path.basename(dirPath);
    // Tìm file đánh dấu ở thư mục dự án và các thư mục cha (monorepo: lockfile nằm ở gốc repo).
    const projectHas = async (names) => {
      for (let d = parent, i = 0; i < 6 && d.startsWith(HOME + '/'); d = path.dirname(d), i++) {
        if (await anyExists(d, names)) return true;
      }
      return false;
    };
    for (const rule of PROJECT_RULES) {
      if (!rule.names.includes(name)) continue;
      if (rule.inside) {
        if (!(await anyExists(dirPath, rule.inside))) continue;
      } else if (rule.markers.length && !(await anyExists(parent, rule.markers))) continue;
      if (rule.excludeIfMarkers && (await anyExists(parent, rule.excludeIfMarkers))) continue;
      const ctx = { projectHas };
      const category = typeof rule.category === 'function' ? await rule.category(ctx) : rule.category;
      const impact = typeof rule.impact === 'function' ? await rule.impact(ctx) : rule.impact;
      return {
        ruleId: rule.id,
        title: rule.title,
        tool: rule.tool,
        path: dirPath,
        project: parent,
        scope: 'project',
        category,
        impact,
        clean: await resolveClean(rule, dirPath, parent),
      };
    }
    return null;
  }

  async function walk(dir, depth) {
    if (signal?.aborted) return;
    let entries;
    try {
      entries = await readLimit(() => listDir(dir));
    } catch (err) {
      if (isPermissionError(err)) skipped.push({ path: tildify(dir), reason: 'macOS yêu cầu quyền truy cập — đã bỏ qua', kind: 'permission' });
      return;
    }
    dirsVisited++;
    if (dirsVisited % 400 === 0) progress('projects', { current: tildify(dir) });

    const jobs = [];
    for (const e of entries) {
      if (!e.isDirectory() || e.isSymbolicLink()) continue; // không theo symlink → không lạc sang ổ khác
      const full = path.join(dir, e.name);
      if (dir === HOME && e.name.startsWith('.')) continue; // ~/.xxx đã xử lý bằng danh mục toàn cục
      if (PROJECT_DIR_NAMES.has(e.name)) {
        jobs.push(
          evaluate(full, dir).then((item) => {
            if (item) return add(item);
            // Không khớp quy tắc: chỉ đi tiếp vào thư mục thường (vd "build" không phải output).
            if (e.name !== 'node_modules' && !e.name.startsWith('.') && depth < MAX_DEPTH) return walk(full, depth + 1);
          }),
        );
        continue;
      }
      if (neverDescend.has(full) || NEVER_DESCEND_NAMES.has(e.name)) continue;
      if (NEVER_DESCEND_SUFFIX.some((s) => e.name.endsWith(s))) continue;
      if (depth < MAX_DEPTH) jobs.push(walk(full, depth + 1));
    }
    await Promise.all(jobs);
  }

  progress('projects', { current: '~' });
  await walk(HOME, 0);

  /* ---------- 4. Đo dung lượng ---------- */
  const list = [...candidates.values()];
  const sizeLimit = limiter(6);
  let sized = 0;
  await Promise.all(
    list.map((item) =>
      sizeLimit(async () => {
        if (signal?.aborted) return;
        item.sizeBytes = item.sizeBytes ?? (await diskUsage(item.path));
        const st = await lstatSafe(item.path);
        item.modifiedAt = st ? st.mtime.toISOString() : null;
        if (item.project) {
          const pst = await lstatSafe(item.project);
          item.projectModifiedAt = pst ? pst.mtime.toISOString() : null;
        }
        sized++;
        if (sized % 5 === 0 || sized === list.length) progress('sizing', { current: tildify(item.path), sized, total: list.length });
      }),
    ),
  );

  const items = list
    .filter((i) => i.sizeBytes >= (i.minBytes ?? MIN_BYTES))
    .map(({ minBytes, ...i }) => ({ ...i, displayPath: tildify(i.path), projectDisplay: i.project ? tildify(i.project) : null }))
    .sort((a, b) => b.sizeBytes - a.sizeBytes);

  progress('done');
  return {
    id: startedAt.replace(/[:.]/g, '-'),
    startedAt,
    finishedAt: new Date().toISOString(),
    dirsVisited,
    items,
    skipped,
  };
}

/* ------------------------------------------------------------------ */
/* Phiên bản / gói cài qua terminal                                     */
/* ------------------------------------------------------------------ */
async function collectInstalled(add) {
  // nvm: các phiên bản Node (trừ bản đang chạy)
  const nvmDir = process.env.NVM_DIR || home('.nvm');
  const current = process.version;
  for (const v of await listSubdirs(path.join(nvmDir, 'versions', 'node'))) {
    const ver = path.basename(v);
    if (ver === current) continue;
    add({
      ruleId: 'nvm-version',
      title: `Node ${ver} (nvm)`,
      tool: 'nvm',
      path: v,
      scope: 'installed',
      category: 'review',
      minBytes: DYNAMIC_MIN_BYTES,
      impact: `Một phiên bản Node cài qua nvm, kèm mọi gói \`npm -g\` cài cho phiên bản này. Dự án nào cần đúng ${ver} (qua .nvmrc) sẽ phải \`nvm install\` lại.`,
      clean: { kind: 'official', cmd: `export NVM_DIR=${q(nvmDir)}; . "$NVM_DIR/nvm.sh" && nvm uninstall ${q(ver)}` },
    });
  }

  // Gói npm toàn cục (của mọi bản Node: nvm + Homebrew)
  const prefixes = new Set();
  for (const v of await listSubdirs(path.join(nvmDir, 'versions', 'node'))) prefixes.add(v);
  for (const p of ['/opt/homebrew', '/usr/local']) if (await isDir(path.join(p, 'lib', 'node_modules'))) prefixes.add(p);
  for (const prefix of prefixes) {
    const root = path.join(prefix, 'lib', 'node_modules');
    const bin = path.join(prefix, 'bin');
    const pkgs = [];
    for (const d of await listSubdirs(root)) {
      const n = path.basename(d);
      if (n.startsWith('@')) for (const s of await listSubdirs(d)) pkgs.push([`${n}/${path.basename(s)}`, s]);
      else pkgs.push([n, d]);
    }
    for (const [name, dir] of pkgs) {
      if (['npm', 'corepack'].includes(name)) continue;
      add({
        ruleId: 'npm-global',
        title: `${name} (npm -g)`,
        tool: 'npm',
        path: dir,
        scope: 'installed',
        category: 'review',
        minBytes: DYNAMIC_MIN_BYTES,
        impact: `Gói CLI cài toàn cục bằng \`npm install -g ${name}\` cho Node tại ${tildify(prefix)}. Gỡ đi thì lệnh của gói này không còn dùng được trong terminal.`,
        clean: { kind: 'official', cmd: `PATH=${q(bin)}:"$PATH" npm uninstall -g ${q(name)}` },
      });
    }
  }

  // Homebrew formulae
  const brew = await which('brew');
  if (brew) {
    const prefix = (await capture('brew', ['--prefix']))?.trim();
    const leaves = new Set(((await capture('brew', ['leaves'])) || '').split('\n').map((s) => s.trim().split('/').pop()).filter(Boolean));
    if (prefix) {
      for (const d of await listSubdirs(path.join(prefix, 'Cellar'))) {
        const name = path.basename(d);
        const isLeaf = leaves.has(name);
        add({
          ruleId: 'brew-formula',
          title: `${name} (Homebrew)`,
          tool: 'brew',
          path: d,
          scope: 'installed',
          category: 'review',
          minBytes: 100 * 1024 * 1024,
          impact: isLeaf
            ? `Gói cài bằng \`brew install ${name}\`. Không gói nào khác phụ thuộc vào nó. Gỡ đi thì lệnh này không còn trong terminal.`
            : `Gói Homebrew \`${name}\` đang là phụ thuộc của gói khác — \`brew uninstall\` sẽ từ chối gỡ. Thường là cài kèm, không nên gỡ.`,
          clean: isLeaf ? { kind: 'official', cmd: `brew uninstall ${q(name)}` } : { kind: 'unavailable', note: 'Là phụ thuộc của gói Homebrew khác — không nên gỡ.' },
        });
      }
    }
  }

  // Xcode iOS/watchOS/tvOS DeviceSupport — mỗi phiên bản là một mục
  for (const base of ['iOS DeviceSupport', 'watchOS DeviceSupport', 'tvOS DeviceSupport', 'visionOS DeviceSupport']) {
    for (const d of await listSubdirs(home('Library', 'Developer', 'Xcode', base))) {
      add({
        ruleId: 'xcode-device-support',
        title: `${base.split(' ')[0]} DeviceSupport ${path.basename(d).split(' ')[0]}`,
        tool: 'xcode',
        path: d,
        scope: 'global',
        category: 'safe',
        minBytes: DYNAMIC_MIN_BYTES,
        impact: 'Symbol debug copy từ thiết bị thật khi cắm vào Xcode. Bản cũ (thiết bị đã lên iOS mới) không còn dùng. Nếu cắm lại thiết bị chạy phiên bản này, Xcode sẽ tự copy lại (mất vài phút).',
        clean: { kind: 'manual', cmd: `rm -rf -- ${q(d)}` },
      });
    }
  }

  // pyenv
  for (const d of await listSubdirs(home('.pyenv', 'versions'))) {
    const ver = path.basename(d);
    add({
      ruleId: 'pyenv-version',
      title: `Python ${ver} (pyenv)`,
      tool: 'pyenv',
      path: d,
      scope: 'installed',
      category: 'review',
      minBytes: DYNAMIC_MIN_BYTES,
      impact: `Phiên bản Python cài qua pyenv cùng gói đã cài trong đó. Dự án dùng .python-version = ${ver} sẽ cần cài lại.`,
      clean: (await which('pyenv')) ? { kind: 'official', cmd: `pyenv uninstall -f ${q(ver)}` } : { kind: 'unavailable', note: 'Cần pyenv để gỡ.' },
    });
  }

  // Các cache khác trong ~/.cache không thuộc quy tắc nào
  const known = new Set(GLOBAL_RULES.flatMap((r) => r.paths));
  for (const d of await listSubdirs(home('.cache'))) {
    if (known.has(d) || d === home('.cache', 'node')) continue;
    add({
      ruleId: 'xdg-cache',
      title: `~/.cache/${path.basename(d)}`,
      tool: 'cache',
      path: d,
      scope: 'global',
      category: 'review',
      minBytes: 50 * 1024 * 1024,
      impact: 'Thư mục cache của một công cụ CLI (chuẩn XDG). Thường tạo lại được, nhưng chưa có quy tắc riêng nên không chắc chắn — hãy kiểm tra công cụ nào tạo ra nó.',
      clean: { kind: 'manual', cmd: `rm -rf -- ${q(d)}` },
    });
  }
}
