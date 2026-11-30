import "server-only";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import { excerptFor, slugify, titleFor, titleFromContent, plain } from "./text";
import type { GroupNode, SearchHit, Sheet, SheetMeta, Tree } from "./types";
import { ALL_SHEETS, TRASH } from "./types";

/** Thrown for bad input; route handlers map it to a 4xx response. */
export class LibraryError extends Error {
  constructor(
    message: string,
    public status = 400,
  ) {
    super(message);
  }
}

function expandHome(p: string): string {
  if (p === "~") return os.homedir();
  if (p.startsWith("~/")) return path.join(/*turbopackIgnore: true*/ os.homedir(), p.slice(2));
  return p;
}

// `turbopackIgnore` comments: these paths are runtime user data, not build inputs to trace.
export const LIBRARY_DIR = path.resolve(/*turbopackIgnore: true*/ 
  expandHome(process.env.LIBRARY_DIR?.trim() || "~/Documents/Writing"),
);
const TRASH_DIR = path.join(/*turbopackIgnore: true*/ LIBRARY_DIR, TRASH);

const WELCOME = `# Welcome

EC Pad is a quiet place to write.
Every note is a plain Markdown file, and every folder is a real folder.

## Shortcuts

- **Cmd+N** new sheet (Cmd+Option+N if the browser keeps Cmd+N)
- **Cmd+Shift+N** new group
- **Cmd+S** save now; sheets also save on their own
- **Cmd+F** find in this sheet, **Cmd+Shift+F** search every sheet
- **Cmd+1**, **Cmd+2**, **Cmd+3** toggle the library, the sheet list, or everything but the editor (Ctrl works too)

## Markdown

Markup stays visible but *quiet*. Headings, **bold**, *italic*, \`inline code\` and [links](https://example.com) are styled in place.

> Deleted sheets go to the Trash, never straight to oblivion.
`;

/**
 * Resolve a library-relative path and refuse anything that escapes LIBRARY_DIR.
 * This is the single gate every filesystem operation goes through.
 */
export function resolveSafe(rel: string): string {
  if (typeof rel !== "string" || rel.includes("\0")) throw new LibraryError("Invalid path");
  const abs = path.resolve(/*turbopackIgnore: true*/ LIBRARY_DIR, rel);
  if (abs !== LIBRARY_DIR && !abs.startsWith(LIBRARY_DIR + path.sep)) {
    throw new LibraryError("Path is outside the library", 403);
  }
  return abs;
}

function toRel(abs: string): string {
  return path.relative(LIBRARY_DIR, abs).split(path.sep).join("/");
}

function sheetPath(rel: string): string {
  const abs = resolveSafe(rel);
  if (!abs.toLowerCase().endsWith(".md")) throw new LibraryError("Not a sheet");
  return abs;
}

async function exists(p: string): Promise<boolean> {
  try {
    await fs.access(p);
    return true;
  } catch {
    return false;
  }
}

let ensured: Promise<void> | null = null;
/** Create and seed the library on first run. */
export function ensureLibrary(): Promise<void> {
  ensured ??= (async () => {
    if (!(await exists(LIBRARY_DIR))) {
      await fs.mkdir(path.join(/*turbopackIgnore: true*/ LIBRARY_DIR, "Welcome"), { recursive: true });
      await fs.writeFile(path.join(/*turbopackIgnore: true*/ LIBRARY_DIR, "Welcome", "Welcome.md"), WELCOME, "utf8");
    }
  })().catch((e) => {
    ensured = null;
    throw e;
  });
  return ensured;
}

const isHidden = (name: string) => name.startsWith(".");
const isSheet = (name: string) => !isHidden(name) && name.toLowerCase().endsWith(".md");

async function readDir(abs: string) {
  try {
    return await fs.readdir(abs, { withFileTypes: true });
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") return [];
    throw e;
  }
}

// ---------- tree ----------

async function buildGroup(abs: string, name: string): Promise<GroupNode> {
  const entries = await readDir(abs);
  const groups = await Promise.all(
    entries
      .filter((e) => e.isDirectory() && !isHidden(e.name))
      .map((e) => buildGroup(path.join(/*turbopackIgnore: true*/ abs, e.name), e.name)),
  );
  groups.sort((a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" }));
  return {
    name,
    path: toRel(abs),
    sheetCount: entries.filter((e) => e.isFile() && isSheet(e.name)).length,
    groups,
  };
}

const total = (g: GroupNode): number => g.groups.reduce((n, c) => n + total(c), g.sheetCount);

export async function getTree(): Promise<Tree> {
  await ensureLibrary();
  const root = await buildGroup(LIBRARY_DIR, "Inbox");
  const trash = await listFilesRecursive(TRASH_DIR);
  return { root, allCount: total(root), trashCount: trash.length };
}

// ---------- sheets ----------

async function listFilesRecursive(abs: string): Promise<string[]> {
  const out: string[] = [];
  const walk = async (dir: string) => {
    for (const e of await readDir(dir)) {
      const p = path.join(/*turbopackIgnore: true*/ dir, e.name);
      if (e.isDirectory() && !isHidden(e.name)) await walk(p);
      else if (e.isFile() && isSheet(e.name)) out.push(p);
    }
  };
  await walk(abs);
  return out;
}

type MetaWithContent = SheetMeta & { content: string };

/** Read a sheet's metadata; null if it vanished between listing and reading. */
async function metaFor(abs: string): Promise<MetaWithContent | null> {
  let content: string;
  let mtime: number;
  try {
    const [c, st] = await Promise.all([fs.readFile(abs, "utf8"), fs.stat(abs)]);
    content = c;
    mtime = st.mtimeMs;
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") return null;
    throw e;
  }
  return {
    path: toRel(abs),
    title: titleFor(content, path.basename(abs)),
    excerpt: excerptFor(content),
    mtime,
    content,
  };
}

async function readMetas(files: string[]): Promise<MetaWithContent[]> {
  return (await Promise.all(files.map(metaFor))).filter((m): m is MetaWithContent => m !== null);
}

/** Files that belong to a group id ("*" = all, ".trash" = trash, else a folder). */
async function filesInGroup(group: string): Promise<string[]> {
  if (group === ALL_SHEETS) return listFilesRecursive(LIBRARY_DIR);
  if (group === TRASH) return listFilesRecursive(TRASH_DIR);
  const abs = resolveSafe(group);
  return (await readDir(abs)).filter((e) => e.isFile() && isSheet(e.name)).map((e) => path.join(/*turbopackIgnore: true*/ abs, e.name));
}

export async function listSheets(group: string, query = ""): Promise<SheetMeta[]> {
  await ensureLibrary();
  const files = await filesInGroup(group);
  const q = query.trim().toLowerCase();
  const metas = await readMetas(files);
  return metas
    .filter((m) => !q || m.content.toLowerCase().includes(q) || m.title.toLowerCase().includes(q))
    .sort((a, b) => b.mtime - a.mtime)
    .map(({ path: p, title, excerpt, mtime }) => ({ path: p, title, excerpt, mtime }));
}

export async function readSheet(rel: string): Promise<Sheet> {
  const abs = sheetPath(rel);
  try {
    const [content, st] = await Promise.all([fs.readFile(abs, "utf8"), fs.stat(abs)]);
    return { path: toRel(abs), content, mtime: st.mtimeMs };
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") throw new LibraryError("Sheet not found", 404);
    throw e;
  }
}

/** Pick a free filename `<base>.md`, `<base>-2.md`, ... in `dir`. */
async function uniqueFile(dir: string, base: string, ext = ".md", ignore?: string): Promise<string> {
  for (let i = 1; ; i++) {
    const candidate = path.join(/*turbopackIgnore: true*/ dir, `${base}${i === 1 ? "" : `-${i}`}${ext}`);
    if (candidate === ignore || !(await exists(candidate))) return candidate;
  }
}

async function groupDir(group: string): Promise<string> {
  if (group === ALL_SHEETS || group === TRASH) return LIBRARY_DIR;
  const abs = resolveSafe(group);
  const st = await fs.stat(abs).catch(() => null);
  if (!st?.isDirectory()) throw new LibraryError("Group not found", 404);
  return abs;
}

export async function createSheet(group: string, content = "", title?: string): Promise<Sheet> {
  await ensureLibrary();
  const dir = await groupDir(group);
  const base = slugify(title ?? titleFromContent(content) ?? "untitled");
  const abs = await uniqueFile(dir, base);
  await fs.writeFile(abs, content, { encoding: "utf8", flag: "wx" });
  return readSheet(toRel(abs));
}

export async function duplicateSheet(rel: string): Promise<Sheet> {
  const src = await readSheet(rel);
  const title = titleFor(src.content, path.basename(src.path));
  const group = path.posix.dirname(src.path);
  return createSheet(group === "." ? "" : group, src.content, `${title} copy`);
}

const UNTITLED = /^untitled(-\d+)?$/i;

/**
 * Save content. A sheet still named "untitled*.md" is renamed to match its
 * title once it has one, so new sheets get real filenames.
 */
export async function writeSheet(rel: string, content: string): Promise<Sheet> {
  let abs = sheetPath(rel);
  if (!(await exists(abs))) throw new LibraryError("Sheet not found", 404);
  await fs.writeFile(abs, content, "utf8");
  const base = path.basename(abs, path.extname(abs));
  const title = titleFromContent(content);
  if (UNTITLED.test(base) && title && slugify(title) !== "untitled") {
    const next = await uniqueFile(path.dirname(abs), slugify(title));
    await fs.rename(abs, next);
    abs = next;
  }
  return readSheet(toRel(abs));
}

/** Rename: set the title heading in the content and rename the file to match. */
export async function renameSheet(rel: string, newTitle: string): Promise<Sheet> {
  const title = newTitle.trim().replace(/\s+/g, " ");
  if (!title) throw new LibraryError("Title is required");
  const { content } = await readSheet(rel);
  const abs = sheetPath(rel);
  const heading = /^(\s{0,3}#{1,6}\s+).+$/m;
  const next = heading.test(content) ? content.replace(heading, `$1${title}`) : `# ${title}\n\n${content}`;
  await fs.writeFile(abs, next, "utf8");
  const target = await uniqueFile(path.dirname(abs), slugify(title), ".md", abs);
  if (target !== abs) await fs.rename(abs, target);
  return readSheet(toRel(target));
}

/** Move a file or folder into .trash (never a permanent delete). */
async function moveToTrash(abs: string): Promise<string> {
  await fs.mkdir(TRASH_DIR, { recursive: true });
  const ext = path.extname(abs);
  const target = await uniqueFile(TRASH_DIR, path.basename(abs, ext), ext);
  await fs.rename(abs, target);
  return toRel(target);
}

export async function trashSheet(rel: string): Promise<string> {
  const abs = sheetPath(rel);
  if (!(await exists(abs))) throw new LibraryError("Sheet not found", 404);
  if (abs.startsWith(TRASH_DIR + path.sep)) throw new LibraryError("Already in Trash");
  return moveToTrash(abs);
}

export async function emptyTrash(): Promise<void> {
  for (const e of await readDir(TRASH_DIR)) {
    await fs.rm(path.join(/*turbopackIgnore: true*/ TRASH_DIR, e.name), { recursive: true, force: true });
  }
}

// ---------- groups ----------

function cleanName(name: unknown): string {
  const n = String(name ?? "")
    .replace(/[/\\:\0]/g, "-")
    .trim()
    .replace(/^\.+/, "");
  if (!n) throw new LibraryError("Group name is required");
  return n.slice(0, 120);
}

function groupPath(rel: string): string {
  const abs = resolveSafe(rel);
  if (abs === LIBRARY_DIR) throw new LibraryError("Cannot modify the library root");
  if (abs === TRASH_DIR || abs.startsWith(TRASH_DIR + path.sep)) throw new LibraryError("Cannot modify Trash");
  return abs;
}

export async function createGroup(parent: string, name: string): Promise<string> {
  await ensureLibrary();
  const dir = await groupDir(parent);
  const abs = await uniqueFile(dir, cleanName(name), "");
  await fs.mkdir(abs);
  return toRel(abs);
}

export async function renameGroup(rel: string, name: string): Promise<string> {
  const abs = groupPath(rel);
  const target = await uniqueFile(path.dirname(abs), cleanName(name), "", abs);
  if (target !== abs) await fs.rename(abs, target);
  return toRel(target);
}

export async function trashGroup(rel: string): Promise<string> {
  const abs = groupPath(rel);
  const st = await fs.stat(abs).catch(() => null);
  if (!st?.isDirectory()) throw new LibraryError("Group not found", 404);
  return moveToTrash(abs);
}

// ---------- search ----------

export async function search(query: string, limit = 50): Promise<SearchHit[]> {
  await ensureLibrary();
  const q = query.trim().toLowerCase();
  if (!q) return [];
  const metas = await readMetas(await listFilesRecursive(LIBRARY_DIR));
  const hits: SearchHit[] = [];
  for (const m of metas) {
    const idx = m.content.toLowerCase().indexOf(q);
    if (idx < 0 && !m.title.toLowerCase().includes(q)) continue;
    const at = Math.max(idx, 0);
    const start = Math.max(0, at - 60);
    const snippet =
      (start > 0 ? "…" : "") +
      plain(m.content.slice(start, at + q.length + 100)).replace(/\s+/g, " ") +
      (at + q.length + 100 < m.content.length ? "…" : "");
    const group = path.posix.dirname(m.path);
    hits.push({
      path: m.path,
      title: m.title,
      excerpt: m.excerpt,
      mtime: m.mtime,
      group: group === "." ? "" : group,
      snippet,
    });
  }
  return hits.sort((a, b) => b.mtime - a.mtime).slice(0, limit);
}
