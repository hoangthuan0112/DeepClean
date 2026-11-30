// Lưu kết quả quét và so sánh với lần quét trước.
import fs from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const DATA_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', 'data');
const HISTORY = path.join(DATA_DIR, 'history.json'); // dung lượng từng mục qua các lần quét
const LATEST = path.join(DATA_DIR, 'latest-scan.json'); // chi tiết lần quét gần nhất
const KEEP = 30;
// Chỉ đánh dấu "tăng" khi tăng ít nhất 1 MB (tránh nhiễu vài KB).
const GROWTH_THRESHOLD = 1024 * 1024;

async function readJson(file, fallback) {
  try {
    return JSON.parse(await fs.readFile(file, 'utf8'));
  } catch {
    return fallback;
  }
}

async function writeJson(file, data) {
  await fs.mkdir(DATA_DIR, { recursive: true });
  const tmp = file + '.tmp';
  await fs.writeFile(tmp, JSON.stringify(data, null, 2));
  await fs.rename(tmp, file);
}

export const loadHistory = () => readJson(HISTORY, { scans: [] });
export const loadLatest = () => readJson(LATEST, null);

/** Gắn thông tin so sánh với lần quét trước vào từng mục. */
export function compare(scan, previous) {
  const prev = new Map((previous?.items || []).map((i) => [i.key, i.sizeBytes]));
  const currentKeys = new Set(scan.items.map((i) => i.key));
  for (const item of scan.items) {
    if (!previous) {
      item.change = { status: 'first' };
    } else if (!prev.has(item.key)) {
      item.change = { status: 'new' };
    } else {
      const delta = item.sizeBytes - prev.get(item.key);
      item.change = {
        status: delta >= GROWTH_THRESHOLD ? 'increased' : delta <= -GROWTH_THRESHOLD ? 'decreased' : 'same',
        previousBytes: prev.get(item.key),
        deltaBytes: delta,
      };
    }
  }
  const gone = (previous?.items || []).filter((i) => !currentKeys.has(i.key));
  scan.comparison = {
    previousScanAt: previous?.finishedAt || null,
    increased: scan.items.filter((i) => i.change.status === 'increased').length,
    newItems: scan.items.filter((i) => i.change.status === 'new').length,
    goneItems: gone.map((i) => ({ key: i.key, path: i.path, title: i.title, sizeBytes: i.sizeBytes })),
    goneBytes: gone.reduce((s, i) => s + i.sizeBytes, 0),
  };
  return scan;
}

/** Ghi lần quét mới: đọc lại lịch sử, so sánh, rồi lưu. */
export async function recordScan(scan) {
  const history = await loadHistory();
  const previous = history.scans.at(-1) || null;
  compare(scan, previous);
  history.scans.push({
    id: scan.id,
    finishedAt: scan.finishedAt,
    totalBytes: scan.items.reduce((s, i) => s + i.sizeBytes, 0),
    items: scan.items.map((i) => ({ key: i.key, path: i.displayPath, title: i.title, sizeBytes: i.sizeBytes })),
  });
  history.scans = history.scans.slice(-KEEP);
  await writeJson(HISTORY, history);
  await writeJson(LATEST, scan);
  return scan;
}

/** Tóm tắt lịch sử cho biểu đồ. */
export async function historySummary() {
  const { scans } = await loadHistory();
  return scans.map((s) => ({ id: s.id, finishedAt: s.finishedAt, totalBytes: s.totalBytes, count: s.items.length }));
}
