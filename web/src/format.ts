export function formatBytes(b: number): string {
  const sign = b < 0 ? '-' : '';
  let v = Math.abs(b);
  if (v < 1024) return `${sign}${v} B`;
  const units = ['KB', 'MB', 'GB', 'TB'];
  let i = -1;
  do {
    v /= 1024;
    i++;
  } while (v >= 1024 && i < units.length - 1);
  return `${sign}${v.toFixed(v >= 100 ? 0 : 1)} ${units[i]}`;
}

export function timeAgo(iso: string | null | undefined): string {
  if (!iso) return '—';
  const s = (Date.now() - new Date(iso).getTime()) / 1000;
  if (s < 60) return 'vừa xong';
  if (s < 3600) return `${Math.floor(s / 60)} phút trước`;
  if (s < 86400) return `${Math.floor(s / 3600)} giờ trước`;
  const d = Math.floor(s / 86400);
  if (d < 30) return `${d} ngày trước`;
  if (d < 365) return `${Math.floor(d / 30)} tháng trước`;
  return `${Math.floor(d / 365)} năm trước`;
}

export const formatDate = (iso: string | null | undefined) => (iso ? new Date(iso).toLocaleString('vi-VN') : '—');
