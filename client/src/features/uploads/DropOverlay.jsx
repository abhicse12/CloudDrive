import { CloudUpload } from 'lucide-react';
import { useRef, useState } from 'react';

/** Only react to dragged FILES, not to text or links dragged around the page. */
const hasFiles = (event) => [...(event.dataTransfer?.types ?? [])].includes('Files');

/**
 * Wraps a page so files can be dropped anywhere on it. Shows a full-window overlay while
 * files are dragged over.
 *
 * dragenter/dragleave fire for every child element the pointer crosses, so a simple
 * on/off flag would flicker. A counter (+1 enter, -1 leave) is 0 only when the drag
 * has really left the whole area.
 */
export function DropOverlay({ onFiles, targetName, children }) {
  const [dragging, setDragging] = useState(false);
  const depth = useRef(0);

  return (
    <div
      className="relative"
      onDragEnter={(event) => {
        if (!hasFiles(event)) return;
        event.preventDefault();
        depth.current += 1;
        setDragging(true);
      }}
      onDragOver={(event) => {
        if (hasFiles(event)) event.preventDefault(); // allows the drop
      }}
      onDragLeave={(event) => {
        if (!hasFiles(event)) return;
        depth.current -= 1;
        if (depth.current <= 0) {
          depth.current = 0;
          setDragging(false);
        }
      }}
      onDrop={(event) => {
        if (!hasFiles(event)) return;
        event.preventDefault(); // otherwise the browser opens the file itself
        depth.current = 0;
        setDragging(false);
        if (event.dataTransfer.files.length) onFiles(event.dataTransfer.files);
      }}
    >
      {children}
      {/* Full-page: covers the whole window (sidebar included) once a drag enters the
          page. It takes the pointer itself, and its drag events bubble up the React tree to
          this wrapper, so a drop anywhere on screen lands here (never in the browser). */}
      {dragging && (
        <div
          aria-hidden="true"
          className="fixed inset-0 z-50 grid place-items-center bg-canvas/70 p-6 backdrop-blur-md"
        >
          <div className="glass flex w-full max-w-lg flex-col items-center rounded-3xl border-2 border-dashed border-focus px-8 py-14 text-center shadow-glow">
            <span className="grid size-16 place-items-center rounded-2xl bg-primary/15 text-brand-600 dark:text-brand-300">
              <CloudUpload className="size-8 motion-safe:animate-pulse" />
            </span>
            <p className="mt-5 text-lg font-semibold">Drop files to upload to {targetName}</p>
            <p className="mt-1 text-sm text-fg-muted">Release anywhere on the page</p>
          </div>
        </div>
      )}
    </div>
  );
}
