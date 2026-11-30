"use client";

import { ListIcon, SidebarIcon } from "@/components/ui/icons";
import type { TextStats } from "@/lib/text";

export type SaveState = "saved" | "saving" | "unsaved";
export type ThemeChoice = "system" | "light" | "dark";

interface StatusBarProps {
  stats: TextStats | null;
  saveState: SaveState;
  theme: ThemeChoice;
  onTheme(t: ThemeChoice): void;
  libraryOpen: boolean;
  listOpen: boolean;
  onToggleLibrary(): void;
  onToggleList(): void;
}

const SAVE_LABEL: Record<SaveState, string> = { saved: "Saved", saving: "Saving…", unsaved: "Unsaved" };
const THEMES: ThemeChoice[] = ["system", "light", "dark"];

/** Footer under the editor: counts, save state, pane toggles, theme. */
export function StatusBar(p: StatusBarProps) {
  const fmt = (n: number) => n.toLocaleString();
  return (
    <footer className="flex h-(--statusbar-height) shrink-0 items-center gap-(--space-5) border-t border-status-border bg-status px-(--space-4) text-ui-sm text-status-fg select-none">
      <div className="flex items-center gap-(--space-1)">
        <ToggleButton label="Toggle library (Cmd+1)" active={p.libraryOpen} onClick={p.onToggleLibrary}>
          <SidebarIcon />
        </ToggleButton>
        <ToggleButton label="Toggle sheet list (Cmd+2)" active={p.listOpen} onClick={p.onToggleList}>
          <ListIcon />
        </ToggleButton>
      </div>

      {p.stats && (
        <div className="flex min-w-0 items-center gap-(--space-5) tabular-nums">
          <span>{fmt(p.stats.words)} words</span>
          <span>{fmt(p.stats.chars)} characters</span>
          <span>{p.stats.readingMinutes} min read</span>
        </div>
      )}

      <div className="ml-auto flex items-center gap-(--space-5)">
        {p.stats && <span aria-live="polite">{SAVE_LABEL[p.saveState]}</span>}
        <div role="radiogroup" aria-label="Theme" className="flex rounded-(--radius-sm) border border-status-border">
          {THEMES.map((t) => (
            <button
              key={t}
              role="radio"
              aria-checked={p.theme === t}
              onClick={() => p.onTheme(t)}
              className={`px-(--space-3) capitalize ${p.theme === t ? "bg-accent-soft text-editor-fg" : "hover:text-editor-fg"}`}
            >
              {t}
            </button>
          ))}
        </div>
      </div>
    </footer>
  );
}

function ToggleButton({
  label,
  active,
  onClick,
  children,
}: {
  label: string;
  active: boolean;
  onClick(): void;
  children: React.ReactNode;
}) {
  return (
    <button
      title={label}
      aria-label={label}
      aria-pressed={active}
      onClick={onClick}
      className={`rounded-(--radius-sm) p-(--space-2) ${active ? "text-editor-fg" : "hover:text-editor-fg"}`}
    >
      {children}
    </button>
  );
}
