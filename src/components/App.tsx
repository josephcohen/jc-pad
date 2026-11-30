"use client";

import { useRouter } from "next/navigation";
import { useCallback, useEffect, useRef, useState, type MouseEvent } from "react";
import { Editor, type EditorHandle } from "@/components/editor/Editor";
import { LibraryPane } from "@/components/library/LibraryPane";
import { SearchOverlay } from "@/components/search/SearchOverlay";
import { SheetList } from "@/components/sheets/SheetList";
import { StatusBar, type SaveState, type ThemeChoice } from "@/components/status/StatusBar";
import { ContextMenu, type MenuItem, type MenuRequest } from "@/components/ui/ContextMenu";
import { useDialogs } from "@/components/ui/Dialog";
import { Divider } from "@/components/ui/Divider";
import { readPersisted, usePersistentState } from "@/hooks/usePersistentState";
import { ApiError, api } from "@/lib/api";
import { excerptFor, stats, titleFor, type TextStats } from "@/lib/text";
import { ALL_SHEETS, INBOX, TRASH, type GroupNode, type SearchHit, type SheetMeta, type Tree } from "@/lib/types";

const AUTOSAVE_MS = 600;

const inTrash = (p: string) => p === TRASH || p.startsWith(TRASH + "/");
const within = (p: string, dir: string) => p === dir || p.startsWith(dir + "/");
const remap = (p: string, from: string, to: string) => (within(p, from) ? to + p.slice(from.length) : p);
const basename = (p: string) => p.split("/").pop() ?? p;

function groupLabel(group: string, tree: Tree | null): string {
  if (group === ALL_SHEETS) return "All Sheets";
  if (group === INBOX) return "Inbox";
  if (group === TRASH) return "Trash";
  return basename(group) || (tree ? "Group" : "");
}

/** Target folder for a new sheet given the selected group. */
const creatableGroup = (g: string) => (g === ALL_SHEETS || inTrash(g) ? INBOX : g);

/**
 * Top-level client app: owns selection, the save pipeline, shortcuts and pane
 * layout. Presentation lives in the pane components.
 */
export function App() {
  // ---- persisted UI state ----
  const [group, setGroup] = usePersistentState<string>("group", ALL_SHEETS);
  const [, setLastSheet] = usePersistentState<string | null>("sheet", null);
  const [panes, setPanes] = usePersistentState("panes", { library: true, list: true });
  const [widths, setWidths] = usePersistentState<{ library: number | null; list: number | null }>("widths", {
    library: null,
    list: null,
  });
  const [expanded, setExpanded] = usePersistentState<string[]>("expanded", []);
  const [theme, setTheme] = usePersistentState<ThemeChoice>("theme", "system");

  // ---- data ----
  const [tree, setTree] = useState<Tree | null>(null);
  const [sheets, setSheets] = useState<SheetMeta[]>([]);
  const [filter, setFilter] = useState("");
  const [currentPath, setCurrentPath] = useState<string | null>(null);
  const [saveState, setSaveState] = useState<SaveState>("saved");
  const [textStats, setTextStats] = useState<TextStats | null>(null);
  const [menu, setMenu] = useState<MenuRequest | null>(null);
  const [searchOpen, setSearchOpen] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const dialogs = useDialogs();

  // ---- save pipeline (refs so it never races React renders) ----
  const editor = useRef<EditorHandle>(null);
  const pathRef = useRef<string | null>(null);
  const textRef = useRef("");
  const dirtyRef = useRef(false);
  const timerRef = useRef<number | undefined>(undefined);
  const chainRef = useRef<Promise<void>>(Promise.resolve());
  const retryRef = useRef<() => void>(() => undefined);
  const loadToken = useRef(0);
  const listToken = useRef(0);
  const groupRef = useRef(group);
  const filterRef = useRef(filter);
  useEffect(() => {
    groupRef.current = group;
    filterRef.current = filter;
  }, [group, filter]);

  const router = useRouter();
  const report = useCallback(
    (e: unknown) => {
      if (e instanceof ApiError && e.status === 401) {
        router.replace("/login");
        return;
      }
      console.error(e);
      setError(e instanceof Error ? e.message : String(e));
    },
    [router],
  );

  /** Update one row in the list after a save, keeping newest-first order. */
  const touchRow = useCallback((oldPath: string, path: string, content: string, mtime: number) => {
    setSheets((list) => {
      if (!list.some((s) => s.path === oldPath)) return list;
      const row: SheetMeta = { path, title: titleFor(content, basename(path)), excerpt: excerptFor(content), mtime };
      return [row, ...list.filter((s) => s.path !== oldPath)];
    });
  }, []);

  /** Write pending edits now. Serialized, so saves never overlap or reorder. */
  const flush = useCallback(
    (keepalive = false) => {
      window.clearTimeout(timerRef.current);
      chainRef.current = chainRef.current.then(async () => {
        const path = pathRef.current;
        if (!dirtyRef.current || !path) return;
        const text = textRef.current;
        dirtyRef.current = false;
        setSaveState("saving");
        try {
          const saved = await api.saveSheet(path, text, keepalive);
          if (saved.path !== path && pathRef.current === path) {
            pathRef.current = saved.path;
            setCurrentPath(saved.path);
            setLastSheet(saved.path);
          }
          touchRow(path, saved.path, text, saved.mtime);
          setSaveState(dirtyRef.current ? "unsaved" : "saved");
        } catch (e) {
          dirtyRef.current = true;
          setSaveState("unsaved");
          report(e);
          timerRef.current = window.setTimeout(() => retryRef.current(), 3000);
        }
      });
      return chainRef.current;
    },
    [report, setLastSheet, touchRow],
  );

  useEffect(() => {
    retryRef.current = () => void flush();
  }, [flush]);

  const onChange = useCallback(
    (text: string) => {
      textRef.current = text;
      dirtyRef.current = true;
      setSaveState("unsaved");
      setTextStats(stats(text));
      window.clearTimeout(timerRef.current);
      timerRef.current = window.setTimeout(() => void flush(), AUTOSAVE_MS);
    },
    [flush],
  );

  const refreshTree = useCallback(() => api.tree().then(setTree).catch(report), [report]);

  const loadList = useCallback(async (g: string, q: string) => {
    const t = ++listToken.current;
    const list = await api.listSheets(g, q);
    if (t === listToken.current) setSheets(list);
    return list;
  }, []);

  const closeSheet = useCallback(async () => {
    loadToken.current++;
    await flush();
    pathRef.current = null;
    textRef.current = "";
    setCurrentPath(null);
    setTextStats(null);
    setLastSheet(null);
    editor.current?.load("", { readOnly: true });
  }, [flush, setLastSheet]);

  const openSheet = useCallback(
    async (path: string, focus = false) => {
      const t = ++loadToken.current;
      await flush();
      try {
        const sheet = await api.readSheet(path);
        if (t !== loadToken.current) return;
        await flush(); // anything typed into the old sheet while loading
        if (t !== loadToken.current) return;
        pathRef.current = sheet.path;
        textRef.current = sheet.content;
        dirtyRef.current = false;
        setCurrentPath(sheet.path);
        setLastSheet(sheet.path);
        setSaveState("saved");
        setTextStats(stats(sheet.content));
        editor.current?.load(sheet.content, { focus, readOnly: inTrash(sheet.path) });
      } catch (e) {
        if (t === loadToken.current) {
          report(e);
          await closeSheet();
        }
      }
    },
    [closeSheet, flush, report, setLastSheet],
  );

  /** Select a group and show a sensible sheet in it. Resolves false if the group is gone. */
  const selectGroup = useCallback(
    async (g: string, keepSheet?: string): Promise<boolean> => {
      setGroup(g);
      setFilter("");
      try {
        const list = await loadList(g, "");
        const want = keepSheet ?? pathRef.current;
        if (want && list.some((s) => s.path === want)) {
          if (want !== pathRef.current) await openSheet(want);
        } else if (list.length) {
          await openSheet(list[0].path);
        } else {
          await closeSheet();
        }
        return true;
      } catch (e) {
        report(e);
        return false;
      }
    },
    [closeSheet, loadList, openSheet, report, setGroup],
  );

  // ---- initial load: tree, last group, last sheet ----
  const booted = useRef(false);
  useEffect(() => {
    if (booted.current) return;
    booted.current = true;
    void refreshTree();
    // Read storage directly: persisted hooks still hold SSR defaults on the first commit.
    const g = readPersisted<string>("group", ALL_SHEETS);
    const s = readPersisted<string | null>("sheet", null);
    void selectGroup(g, s ?? undefined).then(async (ok) => {
      if (ok) return;
      setError(null);
      await selectGroup(ALL_SHEETS);
    });
  }, [refreshTree, selectGroup]);

  useEffect(() => {
    if (!error) return;
    const id = window.setTimeout(() => setError(null), 6000);
    return () => window.clearTimeout(id);
  }, [error]);

  // ---- group filter (debounced) ----
  const filterTimer = useRef<number | undefined>(undefined);
  const onFilter = (q: string) => {
    setFilter(q);
    window.clearTimeout(filterTimer.current);
    filterTimer.current = window.setTimeout(() => void loadList(groupRef.current, q).catch(report), 150);
  };

  // ---- actions ----
  const newSheet = useCallback(async () => {
    try {
      await flush();
      const g = groupRef.current;
      const target = creatableGroup(g);
      const sheet = await api.createSheet(target);
      if (g !== target && g !== ALL_SHEETS) setGroup(target);
      setFilter("");
      await loadList(g === ALL_SHEETS ? ALL_SHEETS : target, "");
      await openSheet(sheet.path, true);
      void refreshTree();
    } catch (e) {
      report(e);
    }
  }, [flush, loadList, openSheet, refreshTree, report, setGroup]);

  const newGroup = useCallback(
    async (parent: string = INBOX) => {
      const name = await dialogs.prompt({
        title: parent ? `New group in “${basename(parent)}”` : "New group",
        placeholder: "Group name",
        confirmLabel: "Create",
      });
      if (!name) return;
      try {
        const { path } = await api.createGroup(parent, name);
        if (parent) setExpanded((x) => (x.includes(parent) ? x : [...x, parent]));
        await refreshTree();
        await selectGroup(path);
      } catch (e) {
        report(e);
      }
    },
    [dialogs, refreshTree, report, selectGroup, setExpanded],
  );

  const renameGroup = async (g: GroupNode) => {
    const name = await dialogs.prompt({ title: "Rename group", initial: g.name, confirmLabel: "Rename" });
    if (!name || name === g.name) return;
    try {
      await flush();
      const { path } = await api.renameGroup(g.path, name);
      if (pathRef.current) {
        const p = remap(pathRef.current, g.path, path);
        pathRef.current = p;
        setCurrentPath(p);
        setLastSheet(p);
      }
      setExpanded((x) => x.map((e) => remap(e, g.path, path)));
      const current = remap(groupRef.current, g.path, path);
      setGroup(current);
      await Promise.all([refreshTree(), loadList(current, filterRef.current)]);
    } catch (e) {
      report(e);
    }
  };

  const deleteGroup = async (g: GroupNode) => {
    const ok = await dialogs.confirm({
      title: `Move “${g.name}” to Trash?`,
      message: "The group and all of its sheets will be moved to the Trash.",
      confirmLabel: "Move to Trash",
      danger: true,
    });
    if (!ok) return;
    try {
      await flush();
      await api.trashGroup(g.path);
      if (pathRef.current && within(pathRef.current, g.path)) await closeSheet();
      await refreshTree();
      if (within(groupRef.current, g.path)) await selectGroup(ALL_SHEETS);
      else await loadList(groupRef.current, filterRef.current);
    } catch (e) {
      report(e);
    }
  };

  const emptyTrash = async () => {
    const ok = await dialogs.confirm({
      title: "Empty Trash?",
      message: "Sheets in the Trash will be permanently deleted. This cannot be undone.",
      confirmLabel: "Empty Trash",
      danger: true,
    });
    if (!ok) return;
    try {
      if (pathRef.current && inTrash(pathRef.current)) await closeSheet();
      await api.emptyTrash();
      await refreshTree();
      if (inTrash(groupRef.current)) await selectGroup(TRASH);
    } catch (e) {
      report(e);
    }
  };

  const renameSheet = async (s: SheetMeta) => {
    const title = await dialogs.prompt({ title: "Rename sheet", initial: s.title, confirmLabel: "Rename" });
    if (!title || title === s.title) return;
    try {
      await flush();
      const renamed = await api.renameSheet(s.path, title);
      if (pathRef.current === s.path) {
        pathRef.current = renamed.path;
        textRef.current = renamed.content;
        setCurrentPath(renamed.path);
        setLastSheet(renamed.path);
        setTextStats(stats(renamed.content));
        editor.current?.load(renamed.content);
      }
      await loadList(groupRef.current, filterRef.current);
    } catch (e) {
      report(e);
    }
  };

  const duplicateSheet = async (s: SheetMeta) => {
    try {
      await flush();
      const copy = await api.duplicateSheet(s.path);
      await loadList(groupRef.current, filterRef.current);
      await openSheet(copy.path);
      void refreshTree();
    } catch (e) {
      report(e);
    }
  };

  const trashSheet = async (s: SheetMeta) => {
    try {
      await flush();
      await api.trashSheet(s.path);
      const index = sheets.findIndex((x) => x.path === s.path);
      const list = await loadList(groupRef.current, filterRef.current);
      if (pathRef.current === s.path) {
        const next = list[Math.min(index, list.length - 1)];
        if (next) await openSheet(next.path);
        else await closeSheet();
      }
      void refreshTree();
    } catch (e) {
      report(e);
    }
  };

  const openHit = async (hit: SearchHit) => {
    await selectGroup(hit.group, hit.path);
  };

  const openMenu = useCallback((e: MouseEvent, items: MenuItem[]) => {
    // Keyboard-activated buttons report 0,0: anchor under the element instead.
    const r = (e.currentTarget as HTMLElement).getBoundingClientRect();
    const fromKeyboard = e.clientX === 0 && e.clientY === 0;
    setMenu({ x: fromKeyboard ? r.left : e.clientX, y: fromKeyboard ? r.bottom : e.clientY, items });
  }, []);
  const closeMenu = useCallback(() => setMenu(null), []);

  // ---- theme ----
  useEffect(() => {
    const root = document.documentElement;
    if (theme === "system") delete root.dataset.theme;
    else root.dataset.theme = theme;
  }, [theme]);

  // ---- keyboard shortcuts ----
  const togglePane = useCallback(
    (which: "library" | "list" | "focus") =>
      setPanes((p) => {
        if (which === "focus") return p.library || p.list ? { library: false, list: false } : { library: true, list: true };
        return { ...p, [which]: !p[which] };
      }),
    [setPanes],
  );

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!(e.metaKey || e.ctrlKey)) return;
      const code = e.code;
      const act = (fn: () => void) => {
        e.preventDefault();
        e.stopPropagation();
        fn();
      };
      if (code === "KeyF" && e.shiftKey) return act(() => setSearchOpen(true));
      if (code === "KeyF" && !document.activeElement?.closest(".cm-editor")) return act(() => editor.current?.find());
      if (code === "KeyN" && e.shiftKey) return act(() => void newGroup());
      if (code === "KeyN") return act(() => void newSheet());
      if (code === "KeyS") return act(() => void flush());
      if (code === "Digit1") return act(() => togglePane("library"));
      if (code === "Digit2") return act(() => togglePane("list"));
      if (code === "Digit3") return act(() => togglePane("focus"));
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, [flush, newGroup, newSheet, togglePane]);

  // ---- never lose text when the tab hides or closes ----
  useEffect(() => {
    const hide = () => {
      if (document.visibilityState === "hidden") void flush(true);
    };
    const unload = () => void flush(true);
    document.addEventListener("visibilitychange", hide);
    window.addEventListener("pagehide", unload);
    return () => {
      document.removeEventListener("visibilitychange", hide);
      window.removeEventListener("pagehide", unload);
    };
  }, [flush]);

  const onBlur = useCallback(() => void flush(), [flush]);
  const onSave = useCallback(() => void flush(), [flush]);

  return (
    <div className="flex h-dvh flex-col">
      <div className="flex min-h-0 flex-1">
        {panes.library && (
          <>
            <aside className="shrink-0" style={{ width: widths.library ?? "var(--pane-library-width)" }}>
              <LibraryPane
                tree={tree}
                selected={group}
                expanded={expanded}
                onToggle={(p) => setExpanded((x) => (x.includes(p) ? x.filter((e) => e !== p) : [...x, p]))}
                onSelect={(g) => void selectGroup(g)}
                onNewGroup={(parent) => void newGroup(parent)}
                onRenameGroup={(g) => void renameGroup(g)}
                onDeleteGroup={(g) => void deleteGroup(g)}
                onEmptyTrash={() => void emptyTrash()}
                openMenu={openMenu}
              />
            </aside>
            <Divider
              minVar="--pane-library-min"
              maxVar="--pane-library-max"
              onResize={(w) => setWidths((x) => ({ ...x, library: w }))}
              onReset={() => setWidths((x) => ({ ...x, library: null }))}
            />
          </>
        )}
        {panes.list && (
          <>
            <section className="shrink-0" style={{ width: widths.list ?? "var(--pane-list-width)" }}>
              <SheetList
                title={groupLabel(group, tree)}
                sheets={sheets}
                selected={currentPath}
                filter={filter}
                isTrash={inTrash(group)}
                onFilter={onFilter}
                onSelect={(p) => void openSheet(p)}
                onNew={() => void newSheet()}
                onRename={(s) => void renameSheet(s)}
                onDuplicate={(s) => void duplicateSheet(s)}
                onTrash={(s) => void trashSheet(s)}
                openMenu={openMenu}
              />
            </section>
            <Divider
              minVar="--pane-list-min"
              maxVar="--pane-list-max"
              onResize={(w) => setWidths((x) => ({ ...x, list: w }))}
              onReset={() => setWidths((x) => ({ ...x, list: null }))}
            />
          </>
        )}
        <main className="relative flex min-w-0 flex-1 flex-col bg-editor">
          <div className="min-h-0 flex-1">
            <Editor ref={editor} onChange={onChange} onBlur={onBlur} onSave={onSave} />
          </div>
          {!currentPath && (
            <div className="pointer-events-none absolute inset-0 flex items-center justify-center text-list-muted">
              No sheet selected
            </div>
          )}
          {error && (
            <button
              onClick={() => setError(null)}
              className="absolute top-(--space-4) right-(--space-4) max-w-80 rounded-(--radius-md) bg-menu px-(--space-4) py-(--space-3) text-left text-ui text-menu-danger shadow-(--menu-shadow)"
            >
              {error}
            </button>
          )}
          <StatusBar
            stats={currentPath ? textStats : null}
            saveState={saveState}
            theme={theme}
            onTheme={setTheme}
            libraryOpen={panes.library}
            listOpen={panes.list}
            onToggleLibrary={() => togglePane("library")}
            onToggleList={() => togglePane("list")}
          />
        </main>
      </div>
      {menu && <ContextMenu menu={menu} onClose={closeMenu} />}
      {searchOpen && <SearchOverlay onClose={() => setSearchOpen(false)} onOpen={(h) => void openHit(h)} />}
      {dialogs.element}
    </div>
  );
}
