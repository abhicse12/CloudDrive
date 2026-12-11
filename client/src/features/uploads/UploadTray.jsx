import { CloudUpload } from 'lucide-react';
import { useDispatch, useSelector } from 'react-redux';
import { dialogOpened, isActive, selectUploadDialog } from './uploadSlice.js';

/**
 * Upload progress toast, bottom-left (toasts use bottom-right), while uploads run with
 * the dialog closed: how many files, which one is going now, and one bar for all of them.
 * Clicking it brings the dialog back. Mounted once, in AppLayout.
 */
export function UploadTray() {
  const dispatch = useDispatch();
  const { dialogOpen, items } = useSelector(selectUploadDialog);
  const active = items.filter(isActive);
  if (dialogOpen || active.length === 0) return null;

  const total = active.reduce((sum, item) => sum + item.size, 0);
  const loaded = active.reduce((sum, item) => sum + item.loaded, 0);
  const percent = total > 0 ? Math.round((loaded / total) * 100) : 0;
  const current = active.find((item) => item.status === 'uploading') ?? active[0];
  const title = `Uploading ${active.length} ${active.length === 1 ? 'file' : 'files'}`;

  return (
    <button
      type="button"
      onClick={() => dispatch(dialogOpened())}
      aria-label={`${title}, ${percent}%. Show details`}
      className="fixed bottom-4 left-4 z-50 w-[calc(100%-2rem)] max-w-xs rounded-2xl border border-border bg-popover p-4 text-left shadow-xl transition-[border-color,box-shadow] duration-200 hover:border-border-strong hover:shadow-glow lg:left-68"
    >
      <span className="flex items-center gap-3">
        <span className="grid size-9 shrink-0 place-items-center rounded-xl bg-primary/15 text-brand-600 dark:text-brand-300">
          <CloudUpload className="size-4.5 motion-safe:animate-pulse" aria-hidden="true" />
        </span>
        <span className="min-w-0 flex-1">
          <span className="block text-sm font-medium">{title}</span>
          <span className="block truncate text-xs text-fg-muted">{current.name}</span>
        </span>
        <span className="text-sm font-semibold tabular-nums">{percent}%</span>
      </span>
      <span
        className="mt-3 block h-1.5 overflow-hidden rounded-full bg-brand-200/50 dark:bg-white/8"
        aria-hidden="true"
      >
        <span
          className="block h-full rounded-full bg-linear-to-r from-brand-600 to-brand-400 shadow-[0_0_10px_var(--glow)] transition-[width] duration-300 motion-reduce:transition-none"
          style={{ width: `${percent}%` }}
        />
      </span>
    </button>
  );
}
