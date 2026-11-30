"use client";

import type { MouseEvent, ReactNode } from "react";
import type { MenuItem } from "@/components/ui/ContextMenu";
import { ChevronIcon, FolderIcon, InboxIcon, MoreIcon, PlusIcon, StackIcon, TrashIcon } from "@/components/ui/icons";
import { ALL_SHEETS, INBOX, TRASH, type GroupNode, type Tree } from "@/lib/types";

interface LibraryPaneProps {
  tree: Tree | null;
  selected: string;
  expanded: string[];
  onToggle(path: string): void;
  onSelect(group: string): void;
  onNewGroup(parent: string): void;
  onRenameGroup(group: GroupNode): void;
  onDeleteGroup(group: GroupNode): void;
  onEmptyTrash(): void;
  openMenu(e: MouseEvent, items: MenuItem[]): void;
}

/** Left pane: All Sheets, Inbox, the group tree, Trash. */
export function LibraryPane(props: LibraryPaneProps) {
  const { tree, selected, onSelect, onNewGroup, onEmptyTrash, openMenu } = props;

  const groupMenu = (g: GroupNode): MenuItem[] => [
    { label: "New Subgroup…", onSelect: () => onNewGroup(g.path) },
    { label: "Rename…", onSelect: () => props.onRenameGroup(g) },
    { label: "Move to Trash", danger: true, onSelect: () => props.onDeleteGroup(g) },
  ];
  const trashMenu: MenuItem[] = [
    { label: "Empty Trash…", danger: true, disabled: !tree?.trashCount, onSelect: onEmptyTrash },
  ];

  return (
    <div className="flex h-full flex-col bg-library text-library-fg select-none">
      <header className="flex h-11 shrink-0 items-center justify-between px-(--space-4) pt-(--space-2)">
        <span className="text-ui-sm font-(--ui-weight-strong) tracking-wide text-library-muted uppercase">Library</span>
        <button
          title="New group (Cmd+Shift+N)"
          aria-label="New group"
          onClick={() => onNewGroup(INBOX)}
          className="rounded-(--radius-sm) p-(--space-2) text-library-muted hover:bg-library-hover hover:text-library-fg"
        >
          <PlusIcon />
        </button>
      </header>

      <nav className="min-h-0 flex-1 overflow-y-auto px-(--space-3) pb-(--space-4)">
        <Row
          icon={<StackIcon />}
          label="All Sheets"
          count={tree?.allCount}
          active={selected === ALL_SHEETS}
          onClick={() => onSelect(ALL_SHEETS)}
        />
        <Row
          icon={<InboxIcon />}
          label="Inbox"
          count={tree?.root.sheetCount}
          active={selected === INBOX}
          onClick={() => onSelect(INBOX)}
        />
        <div className="h-(--space-4)" />
        {tree?.root.groups.map((g) => (
          <GroupBranch key={g.path} group={g} depth={0} {...props} menuFor={groupMenu} />
        ))}
      </nav>

      <div className="shrink-0 border-t border-line px-(--space-3) py-(--space-3)">
        <Row
          icon={<TrashIcon />}
          label="Trash"
          count={tree?.trashCount}
          active={selected === TRASH}
          onClick={() => onSelect(TRASH)}
          onMenu={(e) => openMenu(e, trashMenu)}
        />
      </div>
    </div>
  );
}

function GroupBranch({
  group,
  depth,
  menuFor,
  ...props
}: LibraryPaneProps & { group: GroupNode; depth: number; menuFor(g: GroupNode): MenuItem[] }) {
  const open = props.expanded.includes(group.path);
  const hasChildren = group.groups.length > 0;
  return (
    <>
      <Row
        depth={depth}
        icon={<FolderIcon />}
        label={group.name}
        count={group.sheetCount}
        active={props.selected === group.path}
        onClick={() => props.onSelect(group.path)}
        onMenu={(e) => props.openMenu(e, menuFor(group))}
        chevron={hasChildren ? { open, toggle: () => props.onToggle(group.path) } : undefined}
      />
      {open &&
        group.groups.map((g) => <GroupBranch key={g.path} group={g} depth={depth + 1} menuFor={menuFor} {...props} />)}
    </>
  );
}

interface RowProps {
  icon: ReactNode;
  label: string;
  count?: number;
  active: boolean;
  depth?: number;
  onClick(): void;
  onMenu?(e: MouseEvent): void;
  chevron?: { open: boolean; toggle(): void };
}

function Row({ icon, label, count, active, depth = 0, onClick, onMenu, chevron }: RowProps) {
  return (
    <div
      role="treeitem"
      aria-selected={active}
      tabIndex={0}
      onClick={onClick}
      onKeyDown={(e) => e.key === "Enter" && onClick()}
      onContextMenu={
        onMenu &&
        ((e) => {
          e.preventDefault();
          onMenu(e);
        })
      }
      style={{ paddingLeft: `calc(var(--space-2) + ${depth} * var(--space-5))` }}
      className={`group flex h-(--row-height) cursor-default items-center gap-(--space-2) rounded-(--radius-md) pr-(--space-2) ${
        active ? "bg-library-selected text-library-selected-fg" : "hover:bg-library-hover"
      }`}
    >
      <span
        className="flex w-4 shrink-0 justify-center text-library-muted"
        onClick={(e) => {
          if (!chevron) return;
          e.stopPropagation();
          chevron.toggle();
        }}
      >
        {chevron && <ChevronIcon className={`transition-transform ${chevron.open ? "rotate-90" : ""}`} />}
      </span>
      <span className="shrink-0 text-library-muted">{icon}</span>
      <span className="min-w-0 flex-1 truncate">{label}</span>
      {onMenu && (
        <button
          aria-label={`${label} actions`}
          onClick={(e) => {
            e.stopPropagation();
            onMenu(e);
          }}
          className="hidden rounded-(--radius-sm) p-(--space-1) text-library-muted group-hover:block hover:text-library-fg"
        >
          <MoreIcon />
        </button>
      )}
      {count !== undefined && count > 0 && (
        <span className={`shrink-0 text-ui-sm text-library-muted tabular-nums ${onMenu ? "group-hover:hidden" : ""}`}>
          {count}
        </span>
      )}
    </div>
  );
}
