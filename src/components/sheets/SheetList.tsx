"use client";

import type { MouseEvent } from "react";
import type { MenuItem } from "@/components/ui/ContextMenu";
import { MoreIcon, PlusIcon, SearchIcon } from "@/components/ui/icons";
import { relativeTime } from "@/lib/text";
import type { SheetMeta } from "@/lib/types";

interface SheetListProps {
  title: string;
  sheets: SheetMeta[];
  selected: string | null;
  filter: string;
  isTrash: boolean;
  onFilter(q: string): void;
  onSelect(path: string): void;
  onNew(): void;
  onRename(sheet: SheetMeta): void;
  onDuplicate(sheet: SheetMeta): void;
  onTrash(sheet: SheetMeta): void;
  openMenu(e: MouseEvent, items: MenuItem[]): void;
}

/** Middle pane: the sheets of the selected group, newest first. */
export function SheetList(props: SheetListProps) {
  const { title, sheets, selected, filter, isTrash, onFilter, onSelect, onNew, openMenu } = props;

  const menuFor = (s: SheetMeta): MenuItem[] =>
    isTrash
      ? [{ label: "Duplicate", onSelect: () => props.onDuplicate(s) }]
      : [
          { label: "Rename…", onSelect: () => props.onRename(s) },
          { label: "Duplicate", onSelect: () => props.onDuplicate(s) },
          { label: "Move to Trash", danger: true, onSelect: () => props.onTrash(s) },
        ];

  return (
    <div className="flex h-full flex-col bg-list text-list-fg">
      <header className="flex h-11 shrink-0 items-center justify-between gap-(--space-3) px-(--space-5) pt-(--space-2)">
        <h1 className="min-w-0 truncate text-ui-title font-(--ui-weight-strong)">{title}</h1>
        {!isTrash && (
          <button
            title="New sheet (Cmd+N)"
            aria-label="New sheet"
            onClick={onNew}
            className="rounded-(--radius-sm) p-(--space-2) text-list-muted hover:bg-list-hover hover:text-list-fg"
          >
            <PlusIcon />
          </button>
        )}
      </header>

      <div className="shrink-0 px-(--space-4) pb-(--space-3)">
        <label className="flex items-center gap-(--space-2) rounded-(--radius-md) border border-input-border bg-input px-(--space-3) text-list-muted focus-within:border-accent">
          <SearchIcon className="shrink-0" />
          <input
            type="search"
            value={filter}
            onChange={(e) => onFilter(e.target.value)}
            placeholder="Filter this group"
            className="h-7 min-w-0 flex-1 bg-transparent text-ui text-input-fg outline-none"
          />
        </label>
      </div>

      <ul className="min-h-0 flex-1 overflow-y-auto" role="listbox" aria-label={title}>
        {sheets.length === 0 && (
          <li className="px-(--space-5) py-(--space-6) text-center text-list-muted">
            {filter ? "No matching sheets" : isTrash ? "Trash is empty" : "No sheets yet"}
          </li>
        )}
        {sheets.map((s) => {
          const active = s.path === selected;
          return (
            <li
              key={s.path}
              role="option"
              aria-selected={active}
              tabIndex={0}
              onClick={() => onSelect(s.path)}
              onKeyDown={(e) => e.key === "Enter" && onSelect(s.path)}
              onContextMenu={(e) => {
                e.preventDefault();
                openMenu(e, menuFor(s));
              }}
              className={`group relative cursor-default border-b border-list-row px-(--space-5) py-(--space-4) ${
                active ? "bg-list-selected text-list-selected-fg" : "hover:bg-list-hover"
              }`}
            >
              <div className="flex items-start gap-(--space-2)">
                <div className="min-w-0 flex-1 truncate text-ui-title font-(--ui-weight-strong)">{s.title}</div>
                <button
                  aria-label={`${s.title} actions`}
                  onClick={(e) => {
                    e.stopPropagation();
                    openMenu(e, menuFor(s));
                  }}
                  className="invisible shrink-0 rounded-(--radius-sm) p-(--space-1) text-list-muted group-hover:visible hover:text-list-fg"
                >
                  <MoreIcon />
                </button>
              </div>
              {s.excerpt && <p className="mt-(--space-1) line-clamp-2 text-ui text-list-muted">{s.excerpt}</p>}
              <div className="mt-(--space-2) text-ui-sm text-list-muted">{relativeTime(s.mtime)}</div>
            </li>
          );
        })}
      </ul>
    </div>
  );
}
