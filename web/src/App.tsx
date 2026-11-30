import { BroomOutline, EyeOffOutline, HardDriveOutline, ScanOutline, ShieldCheckOutline, TrendingUpOutline, WarningOutline } from '@photonix/icons';
import {
  Alert,
  Badge,
  Box,
  Button,
  Card,
  Container,
  Flex,
  Grid,
  Heading,
  Progress,
  SearchField,
  SegmentedControl,
  Spinner,
  Stack,
  Switch,
  TabPanel,
  Tabs,
  Text,
  useToast,
} from '@photonix/ultimate';
import { useCallback, useEffect, useMemo, useState, type ReactNode } from 'react';
import { api, type AppState, type Category, type Item, type Progress as ScanProgress, type Scope, type Script } from './api';
import { formatBytes, formatDate, timeAgo } from './format';
import { ItemRow, isSelectable } from './ItemRow';
import { ScriptDialog } from './ScriptDialog';

const TABS_ID = 'result-tabs';
const MB = 1024 * 1024;
const SIZE_OPTIONS = [
  { value: '1', label: 'Tất cả' },
  { value: '50', label: '≥ 50 MB' },
  { value: '200', label: '≥ 200 MB' },
  { value: '1024', label: '≥ 1 GB' },
];
const SCOPE_LABEL: Record<Scope, string> = {
  project: 'Trong thư mục dự án',
  installed: 'Gói & phiên bản cài qua terminal',
  global: 'Cache toàn cục của công cụ',
};
const PHASE_LABEL: Record<ScanProgress['phase'], string> = {
  starting: 'Đang chuẩn bị…',
  global: 'Kiểm tra cache toàn cục của công cụ',
  installed: 'Kiểm tra gói cài qua terminal (nvm, npm -g, Homebrew…)',
  projects: 'Duyệt thư mục dự án (chỉ đọc tên & kích thước)',
  sizing: 'Đo dung lượng',
  done: 'Hoàn tất',
};

const sum = (items: Item[]) => items.reduce((s, i) => s + i.sizeBytes, 0);

function StatCard({ icon, label, value, hint }: { icon: ReactNode; label: string; value: string; hint?: string }) {
  return (
    <Card variant="outlined" p="lg">
      <Stack gap="2xs">
        <Flex gap="xs" align="center">
          {icon}
          <Text variant="body-sm" color="secondary">
            {label}
          </Text>
        </Flex>
        <Text variant="headline-sm" weight="bold">
          {value}
        </Text>
        {hint && (
          <Text variant="body-sm" color="secondary">
            {hint}
          </Text>
        )}
      </Stack>
    </Card>
  );
}

export function App() {
  const { toast } = useToast();
  const [state, setState] = useState<AppState | null>(null);
  const [progress, setProgress] = useState<ScanProgress | null>(null);
  const [tab, setTab] = useState<Category | 'skipped'>('safe');
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [query, setQuery] = useState('');
  const [minMB, setMinMB] = useState('50');
  // Quét chuyên sâu (ngoài home: $TMPDIR, /Applications). Mặc định tắt, nhớ theo trình duyệt.
  const [deep, setDeep] = useState(() => {
    try {
      return localStorage.getItem('deepScan') === '1';
    } catch {
      return false;
    }
  });
  const changeDeep = (on: boolean) => {
    setDeep(on);
    try {
      localStorage.setItem('deepScan', on ? '1' : '0');
    } catch {}
  };
  const [script, setScript] = useState<Script | null>(null);
  const [creating, setCreating] = useState(false);

  const refresh = useCallback(async () => {
    const s = await api.state();
    setState(s);
    setProgress(s.progress);
    return s;
  }, []);

  useEffect(() => {
    refresh();
    const es = new EventSource('/api/events');
    es.addEventListener('scan-start', () => setState((s) => (s ? { ...s, scanning: true } : s)));
    es.addEventListener('scan-progress', (e) => setProgress(JSON.parse((e as MessageEvent).data)));
    es.addEventListener('scan-done', () => {
      setProgress(null);
      refresh();
    });
    es.addEventListener('scan-error', (e) => {
      setProgress(null);
      refresh();
      toast({ variant: 'error', title: 'Quét thất bại', message: JSON.parse((e as MessageEvent).data).error.split('\n')[0] });
    });
    return () => es.close();
  }, [refresh, toast]);

  const latest = state?.latest ?? null;
  const scanning = !!state?.scanning;

  // Giữ lại lựa chọn còn tồn tại sau khi quét lại.
  useEffect(() => {
    if (!latest) return;
    const keys = new Set(latest.items.map((i) => i.key));
    setSelected((s) => new Set([...s].filter((k) => keys.has(k))));
  }, [latest?.id]); // eslint-disable-line react-hooks/exhaustive-deps

  const startScan = async () => {
    setProgress({ phase: 'starting' });
    setState((s) => (s ? { ...s, scanning: true } : s));
    await api.scan({ deep });
  };

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    const min = Number(minMB) * MB;
    return (latest?.items ?? []).filter(
      (i) => i.sizeBytes >= min && (!q || i.displayPath.toLowerCase().includes(q) || i.title.toLowerCase().includes(q) || i.tool.toLowerCase().includes(q)),
    );
  }, [latest, query, minMB]);

  const byCat = useMemo(
    () => ({ safe: filtered.filter((i) => i.category === 'safe'), review: filtered.filter((i) => i.category === 'review') }),
    [filtered],
  );

  const allItems = latest?.items ?? [];
  const selectedItems = allItems.filter((i) => selected.has(i.key));
  const increased = allItems.filter((i) => i.change.status === 'increased');

  const toggle = (key: string, on: boolean) =>
    setSelected((s) => {
      const n = new Set(s);
      if (on) n.add(key);
      else n.delete(key);
      return n;
    });

  const setMany = (items: Item[], on: boolean) =>
    setSelected((s) => {
      const n = new Set(s);
      for (const i of items) if (isSelectable(i)) on ? n.add(i.key) : n.delete(i.key);
      return n;
    });

  const createScript = async () => {
    setCreating(true);
    try {
      setScript(await api.script([...selected]));
    } catch (e) {
      toast({ variant: 'error', title: 'Không tạo được script', message: String((e as Error).message) });
    } finally {
      setCreating(false);
    }
  };

  const reveal = (key: string) => api.reveal(key).catch(() => toast({ variant: 'warning', message: 'Thư mục không còn tồn tại' }));

  const renderList = (items: Item[]) => {
    if (!items.length)
      return (
        <Card variant="outlined" p="2xl">
          <Text align="center" color="secondary">
            Không có mục nào khớp bộ lọc.
          </Text>
        </Card>
      );
    const groups = (['project', 'installed', 'global'] as Scope[]).map((scope) => ({ scope, items: items.filter((i) => i.scope === scope) })).filter((g) => g.items.length);
    return (
      <Stack gap="xl">
        {groups.map((g) => {
          const selectable = g.items.filter(isSelectable);
          const allOn = selectable.length > 0 && selectable.every((i) => selected.has(i.key));
          return (
            <Stack gap="sm" key={g.scope}>
              <Flex justify="between" align="center" wrap gap="sm">
                <Flex gap="xs" align="center">
                  <Text variant="title-md" weight="bold">
                    {SCOPE_LABEL[g.scope]}
                  </Text>
                  <Badge variant="secondary" color="gray" shape="pill" label={`${g.items.length} mục · ${formatBytes(sum(g.items))}`} />
                </Flex>
                {selectable.length > 0 && (
                  <Button variant="tertiary" size="small" onClick={() => setMany(selectable, !allOn)}>
                    {allOn ? 'Bỏ chọn nhóm này' : 'Chọn cả nhóm'}
                  </Button>
                )}
              </Flex>
              {g.items.map((item) => (
                <ItemRow key={item.key} item={item} checked={selected.has(item.key)} onToggle={toggle} onReveal={reveal} />
              ))}
            </Stack>
          );
        })}
      </Stack>
    );
  };

  const tabs = [
    { id: 'safe', label: `Có thể xóa an toàn (${byCat.safe.length})`, icon: <ShieldCheckOutline size={18} /> },
    { id: 'review', label: `Cần xem lại trước khi xóa (${byCat.review.length})`, icon: <WarningOutline size={18} /> },
    { id: 'skipped', label: `Đã bỏ qua (${latest?.skipped.length ?? 0})`, icon: <EyeOffOutline size={18} /> },
  ];

  const pct = progress?.phase === 'sizing' && progress.total ? Math.round(((progress.sized ?? 0) / progress.total) * 100) : undefined;

  return (
    <Box pageBg="secondary" minH="100vh" color="var(--foreground-neutral-primary)">
      <Container maxWidth="xl" padding="xl">
        <Stack gap="xl" pb="6xl">
          {/* Header */}
          <Flex justify="between" align="center" wrap gap="md">
            <Flex gap="md" align="center">
              <Box bg="brand-primary" borderRadius="md" p="xs" color="var(--foreground-neutral-primary-inverse)" display="flex">
                <BroomOutline size={28} />
              </Box>
              <Stack gap="4xs">
                <Heading as="h1" size="headline-md">
                  Deep Clean
                </Heading>
                <Text variant="body-sm" color="secondary">
                  {latest ? `Lần quét gần nhất: ${formatDate(latest.finishedAt)} (${timeAgo(latest.finishedAt)})` : 'Chưa quét lần nào'}
                  {latest?.comparison.previousScanAt ? ` · so với lần quét ${formatDate(latest.comparison.previousScanAt)}` : ''}
                </Text>
              </Stack>
            </Flex>
            <Flex gap="md" align="center">
              <Switch
                size="small"
                label="Quét chuyên sâu"
                title="Quét thêm ngoài thư mục home: bản cập nhật dở dang trong $TMPDIR, bộ cài macOS trong /Applications"
                checked={deep}
                onChange={changeDeep}
                disabled={scanning}
              />
              <Button variant="primary" size="large" leadingIcon={<ScanOutline size={20} />} onClick={startScan} isLoading={scanning} disabled={scanning || !!state?.running}>
                {latest ? 'Quét lại' : 'Bắt đầu quét'}
              </Button>
            </Flex>
          </Flex>

          {/* Tiến trình */}
          {scanning && (
            <Card variant="outlined" p="lg">
              <Stack gap="sm">
                <Flex gap="sm" align="center">
                  <Spinner size="small" />
                  <Text weight="medium">{PHASE_LABEL[progress?.phase ?? 'starting']}</Text>
                  <Text variant="body-sm" color="secondary">
                    {progress?.dirsVisited ? `${progress.dirsVisited.toLocaleString('vi-VN')} thư mục · ${progress.found ?? 0} mục tìm thấy` : ''}
                  </Text>
                </Flex>
                <Progress value={pct ?? (progress?.phase === 'projects' ? 50 : 10)} />
                <Text as="code" variant="body-sm" color="secondary" truncate>
                  {progress?.current ?? ''}
                </Text>
              </Stack>
            </Card>
          )}

          {state?.error && !scanning && <Alert variant="error" title="Lần quét trước bị lỗi" message={state.error.split('\n')[0]} />}

          {!latest && !scanning && (
            <Card variant="outlined" p="3xl">
              <Stack gap="md" align="center">
                <HardDriveOutline size={48} />
                <Heading as="h2" size="title-lg" align="center">
                  Tìm cache & thư mục build còn sót lại
                </Heading>
                <Text color="secondary" align="center">
                  Chỉ đọc tên và kích thước thư mục — không mở nội dung file nào. Bỏ qua iCloud, thư viện Photos, ổ cứng ngoài và thư mục macOS yêu cầu quyền.
                  Không có gì bị xóa cho tới khi bạn tạo script và bấm "Dọn dẹp".
                </Text>
                <Button variant="primary" leadingIcon={<ScanOutline size={20} />} onClick={startScan}>
                  Bắt đầu quét
                </Button>
              </Stack>
            </Card>
          )}

          {latest && (
            <>
              <Grid columns={{ base: 1, sm: 2, lg: 4 }} gap="md">
                <StatCard icon={<HardDriveOutline size={18} />} label="Tổng tìm thấy" value={formatBytes(sum(allItems))} hint={`${allItems.length} mục · ${latest.dirsVisited.toLocaleString('vi-VN')} thư mục đã duyệt`} />
                <StatCard icon={<ShieldCheckOutline size={18} />} label="Có thể xóa an toàn" value={formatBytes(sum(allItems.filter((i) => i.category === 'safe')))} hint={`${allItems.filter((i) => i.category === 'safe').length} mục`} />
                <StatCard icon={<WarningOutline size={18} />} label="Cần xem lại" value={formatBytes(sum(allItems.filter((i) => i.category === 'review')))} hint={`${allItems.filter((i) => i.category === 'review').length} mục`} />
                <StatCard
                  icon={<TrendingUpOutline size={18} />}
                  label="Tăng so với lần trước"
                  value={latest.comparison.previousScanAt ? `+${formatBytes(increased.reduce((s, i) => s + (i.change.deltaBytes ?? 0), 0))}` : '—'}
                  hint={latest.comparison.previousScanAt ? `${increased.length} mục tăng · ${latest.comparison.newItems} mục mới` : 'Lần quét đầu tiên — lần sau sẽ so sánh'}
                />
              </Grid>

              {increased.length > 0 && (
                <Alert
                  variant="warning"
                  title={`${increased.length} mục đã tăng dung lượng kể từ lần quét trước`}
                  message={increased
                    .slice(0, 4)
                    .map((i) => `${i.displayPath} (+${formatBytes(i.change.deltaBytes ?? 0)})`)
                    .join(' · ')}
                />
              )}

              <Stack gap="md">
                <Tabs id={TABS_ID} tabs={tabs} activeTab={tab} onChange={(t) => setTab(t as typeof tab)} variant="line" />
                {tab !== 'skipped' && (
                  <Flex gap="md" align="center" wrap justify="between">
                    <SearchField placeholder="Lọc theo đường dẫn, tên, công cụ…" value={query} onChange={setQuery} onClear={() => setQuery('')} showClear width={360} />
                    <SegmentedControl aria-label="Dung lượng tối thiểu" options={SIZE_OPTIONS} value={minMB} onChange={setMinMB} />
                  </Flex>
                )}
                <TabPanel tabsId={TABS_ID} tabId="safe" activeTab={tab}>
                  {renderList(byCat.safe)}
                </TabPanel>
                <TabPanel tabsId={TABS_ID} tabId="review" activeTab={tab}>
                  <Stack gap="md">
                    <Alert variant="info" message="Các mục này có thể chứa dữ liệu bạn cần, phải cài lại thủ công, hoặc đang được dự án dùng. Đọc phần giải thích trước khi chọn." />
                    {renderList(byCat.review)}
                  </Stack>
                </TabPanel>
                <TabPanel tabsId={TABS_ID} tabId="skipped" activeTab={tab}>
                  <Stack gap="sm">
                    <Text color="secondary" variant="body-sm">
                      Những thư mục sau không được quét: iCloud, thư viện Photos, ổ cứng ngoài, dữ liệu app sandbox và mọi thư mục macOS từ chối quyền truy cập.
                    </Text>
                    {latest.skipped.map((s) => (
                      <Card variant="outlined" p="md" key={s.path + s.reason}>
                        <Flex justify="between" gap="md" align="center">
                          <Text as="code" variant="body-sm" truncate>
                            {s.path}
                          </Text>
                          <Badge variant="secondary" color={s.kind === 'permission' ? 'orange' : 'gray'} shape="pill" label={s.reason} />
                        </Flex>
                      </Card>
                    ))}
                    {latest.comparison.goneItems.length > 0 && (
                      <Text variant="body-sm" color="secondary">
                        Kể từ lần quét trước, {latest.comparison.goneItems.length} mục đã biến mất ({formatBytes(latest.comparison.goneBytes)} được giải phóng).
                      </Text>
                    )}
                  </Stack>
                </TabPanel>
              </Stack>
            </>
          )}
        </Stack>
      </Container>

      {/* Thanh hành động */}
      {latest && (
        <Box position="sticky" bottom={0} zIndex={10} bg="primary" shadow="lg" py="md">
          <Container maxWidth="xl" padding="xl">
            <Flex justify="between" align="center" gap="md" wrap>
              <Stack gap="4xs">
                <Text weight="medium">{selectedItems.length ? `Đã chọn ${selectedItems.length} mục · ${formatBytes(sum(selectedItems))}` : 'Tick chọn các mục muốn dọn'}</Text>
                <Text variant="body-sm" color="secondary">
                  Bước 1: tạo script (chưa xóa gì) · Bước 2: xem lại và bấm "Dọn dẹp"
                </Text>
              </Stack>
              <Flex gap="sm">
                {selectedItems.length > 0 && (
                  <Button variant="secondary" onClick={() => setSelected(new Set())}>
                    Bỏ chọn
                  </Button>
                )}
                <Button variant="primary" leadingIcon={<BroomOutline size={20} />} disabled={!selectedItems.length || scanning} isLoading={creating} onClick={createScript}>
                  Tạo script dọn dẹp
                </Button>
              </Flex>
            </Flex>
          </Container>
        </Box>
      )}

      <ScriptDialog
        script={script}
        onClose={() => setScript(null)}
        onFinished={() => {
          setSelected(new Set());
          startScan();
        }}
      />
    </Box>
  );
}
