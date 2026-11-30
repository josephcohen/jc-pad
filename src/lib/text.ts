/** Pure text helpers shared by server and client. */

const HEADING = /^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$/m;

/** Strip inline markdown markup for display. */
export function plain(s: string): string {
  return s
    .replace(/!\[([^\]]*)\]\([^)]*\)/g, "$1")
    .replace(/\[([^\]]*)\]\([^)]*\)/g, "$1")
    .replace(/[*_~`]+/g, "")
    .replace(/^\s{0,3}(#{1,6}|>|[-+*]|\d+[.)])\s+/gm, "")
    .trim();
}

/** Title from content: first heading, else first non-empty line, else null. */
export function titleFromContent(content: string): string | null {
  const h = content.match(HEADING);
  if (h) return plain(h[1]) || null;
  const line = content.split("\n").find((l) => l.trim().length > 0);
  if (!line) return null;
  return plain(line).slice(0, 120) || null;
}

export function titleFor(content: string, filename: string): string {
  return titleFromContent(content) ?? filename.replace(/\.md$/i, "");
}

/** Body excerpt without the title line. */
export function excerptFor(content: string, max = 180): string {
  const lines = content.split("\n");
  const h = content.match(HEADING);
  let skipped = false;
  const body: string[] = [];
  for (const l of lines) {
    if (!skipped && l.trim()) {
      // Skip the line the title came from (heading, or first non-empty line).
      if (!h || HEADING.test(l)) {
        skipped = true;
        continue;
      }
    }
    if (/^\s*(```|~~~|---\s*$)/.test(l)) continue;
    const p = plain(l);
    if (p) body.push(p);
    if (body.join(" ").length > max) break;
  }
  const text = body.join(" ");
  return text.length > max ? text.slice(0, max).trimEnd() + "…" : text;
}

export function slugify(title: string): string {
  const s = title
    .normalize("NFKD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 60)
    .replace(/-+$/g, "");
  return s || "untitled";
}

export interface TextStats {
  words: number;
  chars: number;
  readingMinutes: number;
}

export function stats(text: string): TextStats {
  const words = (text.match(/[\p{L}\p{N}][\p{L}\p{N}'’_-]*/gu) ?? []).length;
  return { words, chars: text.length, readingMinutes: Math.ceil(words / 200) };
}

export function relativeTime(ms: number, now = Date.now()): string {
  const s = Math.round((now - ms) / 1000);
  if (s < 45) return "Just now";
  const m = Math.round(s / 60);
  if (m < 60) return `${m} min ago`;
  const h = Math.round(m / 60);
  if (h < 24) return `${h} hr ago`;
  const d = Math.round(h / 24);
  if (d === 1) return "Yesterday";
  if (d < 7) return `${d} days ago`;
  return new Date(ms).toLocaleDateString(undefined, {
    month: "short",
    day: "numeric",
    year: new Date(ms).getFullYear() === new Date(now).getFullYear() ? undefined : "numeric",
  });
}
