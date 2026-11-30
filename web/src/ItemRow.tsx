import { FolderOpenOutline, TrendingUpOutline } from '@photonix/icons';
import { Badge, Box, Card, Checkbox, Flex, IconButton, Stack, Text, Tooltip } from '@photonix/ultimate';
import { Fragment } from 'react';
import type { Item } from './api';
import { formatBytes, timeAgo } from './format';

export const isSelectable = (item: Item) => item.clean.kind === 'official' || item.clean.kind === 'manual';

/** Hiển thị `code` trong chuỗi giải thích. */
function RichText({ text }: { text: string }) {
  return (
    <Text variant="body-sm" color="secondary">
      {text.split(/(`[^`]+`)/g).map((part, i) =>
        part.startsWith('`') ? (
          <Text as="code" variant="body-sm" color="primary" key={i}>
            {part.slice(1, -1)}
          </Text>
        ) : (
          <Fragment key={i}>{part}</Fragment>
        ),
      )}
    </Text>
  );
}

function ChangeBadge({ item }: { item: Item }) {
  const c = item.change;
  if (c.status === 'increased')
    return <Badge variant="secondary" color="orange" shape="pill" icon={<TrendingUpOutline size={14} />} label={`Tăng +${formatBytes(c.deltaBytes ?? 0)}`} />;
  if (c.status === 'new') return <Badge variant="secondary" color="blue" shape="pill" label="Mới" />;
  if (c.status === 'decreased') return <Badge variant="secondary" color="green" shape="pill" label={`Giảm ${formatBytes(c.deltaBytes ?? 0)}`} />;
  return null;
}

function CleanBadge({ item }: { item: Item }) {
  switch (item.clean.kind) {
    case 'official':
      return <Badge variant="secondary" color="green" shape="pill" label="Lệnh chính thức" />;
    case 'manual':
      return <Badge variant="secondary" color="gray" shape="pill" label="Xóa thư mục" />;
    case 'guide':
      return <Badge variant="secondary" color="yellow" shape="pill" label="Làm thủ công" />;
    default:
      return <Badge variant="secondary" color="red" shape="pill" label="Không tự dọn" />;
  }
}

function commandText(item: Item) {
  const c = item.clean;
  if (c.kind === 'unavailable') return null;
  const cmd = c.kind === 'manual' ? `rm -rf ${item.displayPath}` : c.cmd;
  return c.cwd ? `cd ${item.projectDisplay ?? c.cwd} && ${cmd}` : cmd;
}

interface Props {
  item: Item;
  checked: boolean;
  onToggle: (key: string, checked: boolean) => void;
  onReveal: (key: string) => void;
}

export function ItemRow({ item, checked, onToggle, onReveal }: Props) {
  const selectable = isSelectable(item);
  const cmd = commandText(item);
  return (
    <Card variant={checked ? 'filled' : 'outlined'} p="md">
      <Flex gap="md" align="start">
        <Box pt="3xs">
          <Checkbox
            checked={checked}
            disabled={!selectable}
            onChange={(v) => onToggle(item.key, v)}
            aria-label={`Chọn ${item.title}`}
          />
        </Box>
        <Stack gap="2xs" flex={1} minW={0}>
          <Flex gap="xs" align="center" wrap>
            <Text variant="title-sm" weight="medium">
              {item.title}
            </Text>
            <Badge variant="primary" color="gray" shape="pill" label={item.tool} />
            <CleanBadge item={item} />
            <ChangeBadge item={item} />
          </Flex>
          <Text as="code" variant="body-sm" color="secondary" truncate title={item.path}>
            {item.displayPath}
          </Text>
          <RichText text={item.impact} />
          {cmd && (
            <Box bg="neutral-secondary" borderRadius="xs" px="xs" py="3xs" alignSelf="start" maxW="100%" overflow="hidden">
              <Text as="code" variant="body-sm" truncate title={cmd}>
                $ {cmd}
              </Text>
            </Box>
          )}
          {item.clean.kind === 'unavailable' && item.clean.note && <RichText text={item.clean.note} />}
          <Text variant="body-sm" color="secondary">
            Sửa lần cuối {timeAgo(item.modifiedAt)}
            {item.projectDisplay ? ` · dự án ${item.projectDisplay} sửa ${timeAgo(item.projectModifiedAt)}` : ''}
          </Text>
        </Stack>
        <Stack gap="2xs" align="end" minW="96px">
          <Text variant="title-md" weight="bold" align="right">
            {formatBytes(item.sizeBytes)}
          </Text>
          {item.change.status === 'increased' && (
            <Text variant="body-sm" color="orange" align="right">
              lần trước {formatBytes(item.change.previousBytes ?? 0)}
            </Text>
          )}
          <Tooltip content="Hiện trong Finder" position="left">
            <IconButton variant="tertiary" size="small" icon={<FolderOpenOutline size={18} />} aria-label="Hiện trong Finder" onClick={() => onReveal(item.key)} />
          </Tooltip>
        </Stack>
      </Flex>
    </Card>
  );
}
