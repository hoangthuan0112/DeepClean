import { Alert, CodeBlock, ConfirmWarningDialog, Dialog, Stack, Text } from '@photonix/ultimate';
import { useEffect, useState } from 'react';
import { api, type Script } from './api';
import { formatBytes } from './format';

type Phase = 'preview' | 'confirm' | 'running' | 'done';

interface Props {
  script: Script | null;
  onClose: () => void;
  onFinished: () => void;
}

export function ScriptDialog({ script, onClose, onFinished }: Props) {
  const [phase, setPhase] = useState<Phase>('preview');
  const [output, setOutput] = useState('');
  const [exitCode, setExitCode] = useState<number | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    setPhase('preview');
    setOutput('');
    setExitCode(null);
    setError(null);
  }, [script?.id]);

  if (!script) return null;

  // Chỉ chạy khi người dùng bấm "Dọn dẹp" rồi xác nhận lần nữa.
  const run = async () => {
    setPhase('running');
    setError(null);
    try {
      const code = await api.run(script.id, (t) => setOutput((o) => o + t));
      setExitCode(code);
    } catch (e) {
      setError(String((e as Error).message));
    }
    setPhase('done');
    onFinished();
  };

  const close = () => {
    if (phase === 'running') return;
    onClose();
  };

  const actions =
    phase === 'preview'
      ? [
          { label: 'Đóng', variant: 'secondary' as const, onClick: close },
          { label: `Dọn dẹp (${formatBytes(script.totalBytes)})`, variant: 'primary' as const, onClick: () => setPhase('confirm') },
        ]
      : phase === 'running'
        ? [{ label: 'Đang dọn dẹp…', variant: 'secondary' as const, disabled: true }]
        : phase === 'done'
          ? [{ label: 'Xong', variant: 'primary' as const, onClick: close }]
          : [];

  const cleanOutput = output.replace(/\n?__EXIT__ \d+\n?/, '\n');

  return (
    <>
      <Dialog
        open={phase !== 'confirm'}
        onClose={close}
        title={phase === 'preview' ? 'Script dọn dẹp đã sẵn sàng' : 'Kết quả dọn dẹp'}
        description={
          phase === 'preview'
            ? `${script.itemCount} mục · ${script.stepCount} bước · ước tính ${formatBytes(script.totalBytes)}. Chưa có gì bị xóa — script chỉ chạy khi bạn bấm "Dọn dẹp".`
            : `Script: ${script.displayFile}`
        }
        size="xlarge"
        headerAlign="left"
        actions={actions}
        closeOnOverlayClick={phase !== 'running'}
        closeOnEscape={phase !== 'running'}
        showCloseButton={phase !== 'running'}
      >
        <Stack gap="md">
          {phase === 'preview' && (
            <>
              <Text variant="body-sm" color="secondary">
                Đã lưu tại{' '}
                <Text as="code" variant="body-sm" color="primary">
                  {script.displayFile}
                </Text>
                . Bạn cũng có thể tự chạy bằng <Text as="code" variant="body-sm" color="primary">bash {script.displayFile}</Text>
              </Text>
              <CodeBlock title={script.id + '.sh'} code={script.content} language="bash" maxHeight={460} />
            </>
          )}
          {(phase === 'running' || phase === 'done') && (
            <>
              {phase === 'done' && !error && (
                <Alert
                  variant={exitCode === 0 ? 'success' : 'warning'}
                  title={exitCode === 0 ? 'Dọn dẹp hoàn tất' : 'Dọn dẹp xong nhưng có bước lỗi'}
                  message={exitCode === 0 ? 'Đang quét lại để cập nhật dung lượng…' : 'Xem log bên dưới để biết bước nào lỗi. Đang quét lại để cập nhật dung lượng…'}
                />
              )}
              {error && <Alert variant="error" title="Không chạy được script" message={error} />}
              <CodeBlock title={phase === 'running' ? 'Đang chạy…' : 'Log'} code={cleanOutput || '…'} language="bash" maxHeight={460} />
            </>
          )}
        </Stack>
      </Dialog>
      <ConfirmWarningDialog
        open={phase === 'confirm'}
        onClose={() => setPhase('preview')}
        title="Chạy script dọn dẹp?"
        description={`Sẽ chạy ${script.stepCount} bước cho ${script.itemCount} mục và giải phóng khoảng ${formatBytes(script.totalBytes)}. Dữ liệu đã xóa không thể khôi phục.`}
        actions={[
          { label: 'Hủy', variant: 'secondary', onClick: () => setPhase('preview') },
          { label: 'Dọn dẹp', variant: 'primary', onClick: run },
        ]}
      />
    </>
  );
}
