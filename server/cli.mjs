// Quét từ terminal (không cần UI): npm run scan  (thêm -- --deep để quét chuyên sâu ngoài home)
import { recordScan } from './history.mjs';
import { scan } from './scanner.mjs';
import { formatBytes } from './scripts.mjs';

const t0 = Date.now();
const result = await recordScan(
  await scan({
    deep: process.argv.includes('--deep'),
    onProgress: (p) => process.stderr.write(`\r[${p.phase}] ${p.dirsVisited} thư mục, ${p.found} mục ${String(p.current || '').slice(-60).padEnd(60)}`),
  }),
);
process.stderr.write('\n');
const mark = (i) => ({ increased: `▲ +${formatBytes(i.change.deltaBytes)}`, new: 'MỚI', decreased: '▼', same: '', first: '' })[i.change.status];
for (const cat of ['safe', 'review']) {
  const items = result.items.filter((i) => i.category === cat);
  console.log(`\n== ${cat === 'safe' ? 'Có thể xóa an toàn' : 'Cần xem lại trước khi xóa'} (${items.length}, ${formatBytes(items.reduce((s, i) => s + i.sizeBytes, 0))})`);
  for (const i of items.slice(0, 40)) console.log(`${formatBytes(i.sizeBytes).padStart(9)}  ${i.title.padEnd(32)} ${i.displayPath}  [${i.clean.kind}] ${mark(i)}`);
}
console.log(`\nBỏ qua: ${result.skipped.length} · ${result.dirsVisited} thư mục · ${((Date.now() - t0) / 1000).toFixed(1)}s`);
