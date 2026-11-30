export type Category = 'safe' | 'review';
export type Scope = 'project' | 'global' | 'installed';

export interface CleanAction {
  kind: 'official' | 'manual' | 'guide' | 'unavailable';
  cmd?: string;
  cwd?: string | null;
  note?: string;
}

export interface Change {
  status: 'first' | 'new' | 'increased' | 'decreased' | 'same';
  previousBytes?: number;
  deltaBytes?: number;
}

export interface Item {
  id: string;
  key: string;
  ruleId: string;
  title: string;
  tool: string;
  path: string;
  displayPath: string;
  project?: string;
  projectDisplay?: string | null;
  scope: Scope;
  category: Category;
  impact: string;
  clean: CleanAction;
  sizeBytes: number;
  modifiedAt: string | null;
  projectModifiedAt?: string | null;
  change: Change;
}

export interface Skipped {
  path: string;
  reason: string;
  kind: 'policy' | 'permission';
}

export interface ScanResult {
  id: string;
  startedAt: string;
  finishedAt: string;
  dirsVisited: number;
  items: Item[];
  skipped: Skipped[];
  comparison: {
    previousScanAt: string | null;
    increased: number;
    newItems: number;
    goneItems: { key: string; path: string; title: string; sizeBytes: number }[];
    goneBytes: number;
  };
}

export interface Progress {
  phase: 'starting' | 'global' | 'installed' | 'projects' | 'sizing' | 'done';
  dirsVisited?: number;
  found?: number;
  current?: string;
  sized?: number;
  total?: number;
}

export interface AppState {
  scanning: boolean;
  progress: Progress | null;
  error: string | null;
  running: string | null;
  latest: ScanResult | null;
  history: { id: string; finishedAt: string; totalBytes: number; count: number }[];
}

export interface Script {
  id: string;
  file: string;
  displayFile: string;
  content: string;
  itemCount: number;
  stepCount: number;
  totalBytes: number;
}

async function request<T>(url: string, init?: RequestInit): Promise<T> {
  const res = await fetch(url, { ...init, headers: { 'Content-Type': 'application/json', ...init?.headers } });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
  return data as T;
}

export const api = {
  state: () => request<AppState>('/api/state'),
  scan: (options: { deep?: boolean } = {}) =>
    request<{ started: boolean }>('/api/scan', { method: 'POST', body: JSON.stringify(options) }).catch(() => ({ started: false })),
  script: (keys: string[]) => request<Script>('/api/script', { method: 'POST', body: JSON.stringify({ keys }) }),
  reveal: (key: string) => request('/api/reveal', { method: 'POST', body: JSON.stringify({ key }) }),
  /** Chạy script đã tạo — chỉ được gọi sau khi người dùng bấm "Dọn dẹp" và xác nhận. */
  async run(id: string, onChunk: (text: string) => void): Promise<number> {
    const res = await fetch('/api/run', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ id, confirm: 'RUN_CLEANUP' }),
    });
    if (!res.ok || !res.body) {
      const data = await res.json().catch(() => ({}));
      throw new Error(data.error || `HTTP ${res.status}`);
    }
    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let all = '';
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      const text = decoder.decode(value, { stream: true });
      all += text;
      onChunk(text);
    }
    const m = all.match(/__EXIT__ (\d+)/);
    return m ? Number(m[1]) : -1;
  },
};
