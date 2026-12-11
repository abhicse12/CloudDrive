import { ArrowDownWideNarrow, ArrowUpNarrowWide, Check, LayoutGrid, List } from 'lucide-react';
import { CATEGORIES } from '../../components/files/fileCategories.js';
import { DropdownMenu } from '../../components/ui/DropdownMenu.jsx';

const SORT_LABELS = { name: 'Name', createdAt: 'Date added', size: 'Size' };

const chip = (active) =>
  `shrink-0 rounded-full border px-3 py-1 text-xs font-medium transition-[color,background-color,border-color] duration-200 ${
    active
      ? 'border-primary bg-primary text-on-primary'
      : 'border-border bg-surface-muted text-fg-muted hover:border-border-strong hover:text-fg'
  }`;

/** Category filter chips on the left; sort and grid/list on the right. */
export function FilesToolbar({ params, onChange, viewMode, onViewModeChange }) {
  const { category, sortBy, sortOrder } = params;
  const ascending = sortOrder === 'asc';

  return (
    <div className="flex flex-wrap items-center justify-between gap-3">
      {/* A group of toggle buttons; aria-pressed tells screen readers which is on. */}
      <div role="group" aria-label="Filter by type" className="flex gap-2 overflow-x-auto pb-1">
        <button
          type="button"
          aria-pressed={!category}
          onClick={() => onChange({ category: null })}
          className={chip(!category)}
        >
          All
        </button>
        {Object.entries(CATEGORIES).map(([key, { label }]) => (
          <button
            key={key}
            type="button"
            aria-pressed={category === key}
            onClick={() => onChange({ category: category === key ? null : key })}
            className={chip(category === key)}
          >
            {label}
          </button>
        ))}
      </div>

      <div className="flex items-center gap-1">
        <DropdownMenu
          label={`Sort by ${SORT_LABELS[sortBy]}`}
          triggerClassName="flex items-center gap-1.5 rounded-lg px-2.5 py-1.5 text-sm text-fg-muted hover:bg-surface-muted hover:text-fg"
          trigger={<span>Sort: {SORT_LABELS[sortBy]}</span>}
          items={Object.entries(SORT_LABELS).map(([field, label]) => ({
            label,
            Icon: field === sortBy ? Check : undefined,
            onSelect: () => onChange({ sortBy: field }),
          }))}
        />
        <button
          type="button"
          onClick={() => onChange({ sortOrder: ascending ? 'desc' : 'asc' })}
          aria-label={
            ascending ? 'Sorted ascending. Sort descending' : 'Sorted descending. Sort ascending'
          }
          title={ascending ? 'Ascending' : 'Descending'}
          className="rounded-lg p-2 text-fg-muted hover:bg-surface-muted hover:text-fg"
        >
          {ascending ? (
            <ArrowUpNarrowWide className="size-4" aria-hidden="true" />
          ) : (
            <ArrowDownWideNarrow className="size-4" aria-hidden="true" />
          )}
        </button>

        <div
          role="group"
          aria-label="View"
          className="ml-1 flex gap-0.5 rounded-xl border border-border bg-surface-muted p-0.5"
        >
          {[
            ['grid', 'Grid view', LayoutGrid],
            ['list', 'List view', List],
          ].map(([mode, label, Icon]) => (
            <button
              key={mode}
              type="button"
              aria-label={label}
              aria-pressed={viewMode === mode}
              onClick={() => onViewModeChange(mode)}
              // The active view is a small gold pill.
              className={`rounded-lg p-1.5 transition-[color,background-color] duration-200 ${
                viewMode === mode
                  ? 'bg-primary text-on-primary shadow-sm'
                  : 'text-fg-muted hover:text-fg'
              }`}
            >
              <Icon className="size-4" aria-hidden="true" />
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}
