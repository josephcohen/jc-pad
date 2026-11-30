#!/usr/bin/env python3
"""One-time import of a legacy Markdown XL writing library into EC Pad.

Reads the legacy app's library (group folders with an Info plist, and sheet
packages holding Content.xml) WITHOUT changing anything there, converts every
live sheet to a plain, standard Markdown file, verifies the result, and only
then moves the finished tree into place in one step.

    python3 apple/tools/import_legacy_library.py            # import + verify + move
    python3 apple/tools/import_legacy_library.py --dry-run  # convert + verify only
    python3 apple/tools/import_legacy_library.py --force-into ~/Documents/Writing/Imported-2

Standard library only. Filenames use the same slug rules as the app
(`MarkdownText.slugify` / web `src/lib/text.ts`). Output has no front matter
and no app metadata.
"""

from __future__ import annotations

import argparse
import difflib
import os
import plistlib
import re
import shutil
import sys
import tempfile
import unicodedata
import xml.etree.ElementTree as ET
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path

# The legacy app's library (read only). These two constants are the only place
# the source app's identifiers appear.
SOURCE_CONTAINER = "X5AZV975AG~com~soulmen~ulysses3"
DEFAULT_SOURCE = Path.home() / "Library/Mobile Documents" / SOURCE_CONTAINER / "Documents/Library"
DEFAULT_DEST = Path.home() / "Documents/Writing/Imported"

GROUP_SUFFIX = "-ulgroup"
SHEET_SUFFIX = ".ulysses"
TRASH_DIR = "Trash-ultrash"
ROOT_GROUPS = "Groups-ulgroup"   # children become top-level folders
UNFILED = "Unfiled-ulgroup"      # becomes "Inbox"
UNFILED_NAME = "Inbox"
ASSETS = "assets"
MATCH_THRESHOLD = 0.98
OBJ = "￼"  # object replacement char used around inline elements in Text.txt


# --------------------------------------------------------------------------
# Slugs and titles: ported from apple/.../Model/MarkdownText.swift (text.ts)
# --------------------------------------------------------------------------

_HEADING = re.compile(r"^\s{0,3}#{1,6}\s+(.+?)\s*#*\s*$", re.M)
_IMAGE = re.compile(r"!\[([^\]]*)\]\([^)]*\)")
_LINK = re.compile(r"\[([^\]]*)\]\([^)]*\)")
_EMPH_MARKS = re.compile(r"[*_~`]+")
_BLOCK_MARKS = re.compile(r"^\s{0,3}(#{1,6}|>|[-+*]|\d+[.)])\s+", re.M)


def plain(s: str) -> str:
    out = _IMAGE.sub(r"\1", s)
    out = _LINK.sub(r"\1", out)
    out = _EMPH_MARKS.sub("", out)
    out = _BLOCK_MARKS.sub("", out)
    return out.strip()


def title_from_content(content: str) -> str | None:
    m = _HEADING.search(content)
    if m:
        t = plain(m.group(1))
        return t or None
    for line in content.split("\n"):
        if line.strip():
            t = plain(line)[:120]
            return t or None
    return None


def slugify(title: str) -> str:
    s = "".join(c for c in unicodedata.normalize("NFKD", title) if not 0x300 <= ord(c) <= 0x36F).lower()
    s = re.sub(r"[^a-z0-9]+", "-", s)
    s = re.sub(r"^-+|-+$", "", s)
    s = re.sub(r"-+$", "", s[:60])
    return s or "untitled"


def clean_group_name(name: str) -> str:
    """Same rules as LibraryStore.cleanName."""
    n = re.sub(r"[/\\:\x00]", "-", name).strip()
    n = n.lstrip(".")
    return (n or "Untitled group")[:120]


def unique_name(taken: set[str], base: str, ext: str = "") -> str:
    i = 1
    while True:
        cand = f"{base}{'' if i == 1 else f'-{i}'}{ext}"
        if cand.lower() not in taken:
            taken.add(cand.lower())
            return cand
        i += 1


# --------------------------------------------------------------------------
# Conversion
# --------------------------------------------------------------------------

@dataclass
class Stats:
    groups: int = 0
    sheets: int = 0
    trash_skipped: int = 0
    non_sheet_entries: int = 0
    annotations_dropped: int = 0
    keywords_dropped: int = 0
    notes_dropped: int = 0
    images_copied: int = 0
    videos_copied: int = 0
    files_copied: int = 0
    media_missing: int = 0
    links_without_url: int = 0
    marks_flattened: int = 0
    comments_kept_as_text: int = 0
    tables: int = 0
    unknown: Counter = field(default_factory=Counter)


INLINE_WRAP = {"strong": "**", "emph": "*", "delete": "~~"}
PLAIN_KINDS = {"mark", "inlineNative", "inlineComment"}
ALWAYS_ESCAPED = set("\\`*_[]~")


def _escape_text(s: str) -> str:
    """Raw prose -> Markdown: escape only characters that would turn into markup."""
    s = s.replace("\\", "\\\\")
    s = re.sub(r"([*`~])", r"\\\1", s)
    # Underscores only at word edges (intraword `_` is never emphasis).
    s = re.sub(r"(?<![^\W_])_|_(?![^\W_])", r"\\_", s)
    s = re.sub(r"<(?=[A-Za-z/!?])", r"\\<", s)
    return s


def _wrap(marker: str, inner: str) -> str:
    """`**x**`, moving edge whitespace outside the markers (CommonMark needs that)."""
    core = inner.strip()
    if not core:
        return inner
    lead = inner[: len(inner) - len(inner.lstrip())]
    trail = inner[len(inner.rstrip()):]
    return f"{lead}{marker}{core}{marker}{trail}"


class SheetConverter:
    def __init__(self, sheet_dir: Path, stats: Stats, assets_dir: Path, taken_assets: set[str]):
        self.sheet_dir = sheet_dir
        self.stats = stats
        self.assets_dir = assets_dir
        self.taken_assets = taken_assets
        self.media = sorted(os.listdir(sheet_dir / "Media")) if (sheet_dir / "Media").is_dir() else []
        self.copied: list[Path] = []

    # ---- media ----
    def copy_media(self, ident: str, kind: str) -> str | None:
        match = next((m for m in self.media if ident and ident in m), None)
        if not match:
            self.stats.media_missing += 1
            return None
        src = self.sheet_dir / "Media" / match
        stem, ext = os.path.splitext(match)
        stem = re.sub(r"\.[0-9a-f]{32}$", "", stem)  # drop the content hash
        name = unique_name(self.taken_assets, slugify(stem) if slugify(stem) != "untitled" else kind, ext.lower())
        self.assets_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, self.assets_dir / name)
        self.copied.append(self.assets_dir / name)
        if kind == "image":
            self.stats.images_copied += 1
        elif kind == "video":
            self.stats.videos_copied += 1
        else:
            self.stats.files_copied += 1
        return f"{ASSETS}/{name}"

    # ---- inline ----
    def inline(self, node: ET.Element, skip_first_text: bool = False) -> str:
        """Children + tails of `node` (not its own tail), as Markdown."""
        out: list[str] = []
        if node.text and not skip_first_text:
            out.append(_escape_text(node.text))
        for ch in node:
            if ch.tag in ("tags", "attribute"):
                pass
            elif ch.tag == "element":
                out.append(self.element(ch))
            elif ch.tag == "escape":
                out.append(self.escape(ch.text or ""))
            elif ch.tag == "string":
                out.append(self.inline(ch))
            else:
                self.stats.unknown[f"inline:{ch.tag}"] += 1
                out.append(_escape_text("".join(ch.itertext())))
            if ch.tail:
                out.append(_escape_text(ch.tail))
        return "".join(out)

    def escape(self, text: str) -> str:
        ch = text[1:] if text.startswith("\\") and len(text) > 1 else text
        if ch in ALWAYS_ESCAPED:
            return "\\" + ch
        return ch  # line-start markers are protected by protect_start()

    def element(self, e: ET.Element) -> str:
        kind = e.get("kind")
        attrs = {a.get("identifier"): a for a in e.findall("attribute")}
        inner = self.inline(e)
        unclosed = e.get("closed") == "no"
        if kind in INLINE_WRAP:
            return inner if unclosed else _wrap(INLINE_WRAP[kind], inner)
        if kind == "code":
            raw = "".join(t for t in _text_without_attributes(e))
            if unclosed or not raw.strip():
                return _escape_text(raw)
            fence = "``" if "`" in raw else "`"
            pad = " " if raw.startswith("`") or raw.endswith("`") else ""
            return f"{fence}{pad}{raw}{pad}{fence}"
        if kind == "link":
            url = (attrs["URL"].text or "").strip() if "URL" in attrs else ""
            if not url:
                self.stats.links_without_url += 1
                return inner
            dest = f"<{url}>" if re.search(r"[\s()<>]", url) else url
            if not inner.strip():
                return f"<{url}>" if re.fullmatch(r"https?://[^\s<>]+", url) else f"[{_escape_text(url)}]({dest})"
            return _wrap_keep(inner, f"[{inner.strip()}]({dest})")
        if kind in ("image", "video"):
            ident = (attrs.get(kind).text or "").strip() if kind in attrs else ""
            path = self.copy_media(ident, kind)
            return f"![]({path})" if path else ""
        if kind == "annotation":
            self.stats.annotations_dropped += 1
            return inner
        if kind in PLAIN_KINDS:
            if kind == "mark":
                self.stats.marks_flattened += 1
            if kind == "inlineComment":
                self.stats.comments_kept_as_text += 1
            return inner
        self.stats.unknown[f"element:{kind}"] += 1
        return inner

    # ---- tables ----
    def table(self, p: ET.Element) -> list[str]:
        self.stats.tables += 1
        tbl = p.find("./attribute/table")
        if tbl is None:
            return []
        rows = []
        for row in tbl.findall("row"):
            cells = []
            for cell in row.findall("cell"):
                paras = [self.inline(q).strip() for q in cell.iter("p")]
                cells.append(" ".join(x for x in paras if x).replace("|", "\\|"))
            rows.append(cells)
        if not rows:
            return []
        width = max(len(r) for r in rows)
        rows = [r + [""] * (width - len(r)) for r in rows]
        lines = ["| " + " | ".join(rows[0]) + " |", "| " + " | ".join(["---"] * width) + " |"]
        lines += ["| " + " | ".join(r) + " |" for r in rows[1:]]
        return lines


def _wrap_keep(inner: str, link: str) -> str:
    lead = inner[: len(inner) - len(inner.lstrip())]
    trail = inner[len(inner.rstrip()):] if inner.strip() else ""
    return f"{lead}{link}{trail}"


def _text_without_attributes(node: ET.Element):
    if node.text:
        yield node.text
    for ch in node:
        if ch.tag != "attribute":
            yield from _text_without_attributes(ch)
        if ch.tail:
            yield ch.tail


_START_RULES = [
    (re.compile(r"^([-+*])(?=\s|$)"), r"\\\1"),
    (re.compile(r"^(#{1,6})(?=\s|$)"), r"\\\1"),
    (re.compile(r"^>"), r"\\>"),
    (re.compile(r"^(\d{1,9})([.)])(?=\s|$)"), r"\1\\\2"),
    (re.compile(r"^(=+\s*)$"), r"\\\1"),
    (re.compile(r"^([-*_])(?=(?:\s*\1){2,}\s*$)"), r"\\\1"),
    (re.compile(r"^(```|~~~)"), r"\\\1"),
]


def protect_start(s: str) -> str:
    """Escape a line start that would otherwise parse as a block (list, heading, rule...)."""
    for rx, rep in _START_RULES:
        if rx.search(s):
            return rx.sub(rep, s, count=1)
    return s


_INTRAWORD_US = re.compile(r"(?<=[^\W_])\\_(?=[^\W_])")
_TASK = re.compile(r"^\\?\[([ xX])\\?\]\s+")


def paragraph_parts(p: ET.Element) -> tuple[int, list[str], str]:
    """(indent level, block kinds, list marker text) from a paragraph's <tags>."""
    level = 0
    kinds: list[str] = []
    marker = ""
    tags = p.find("tags")
    if tags is not None:
        for t in tags.findall("tag"):
            kind = t.get("kind")
            text = t.text or ""
            if kind is None:
                level += text.count("\t") + text.count("    ") or (1 if text.strip() == "" and text else 0)
            else:
                kinds.append(kind)
                if kind in ("unorderedList", "orderedList"):
                    lead = len(text) - len(text.lstrip(" "))
                    level += lead // 2
                    marker = text.strip()
    return level, kinds, marker


def convert_sheet(sheet_dir: Path, stats: Stats, assets_dir: Path, taken_assets: set[str]) -> tuple[str, SheetConverter]:
    root = ET.parse(sheet_dir / "Content.xml").getroot()
    conv = SheetConverter(sheet_dir, stats, assets_dir, taken_assets)
    lines: list[str] = []
    code: list[str] | None = None
    stack: list[tuple[int, int]] = []  # (level, content column) of open list items

    def close_code():
        nonlocal code
        if code is not None:
            body = "\n".join(code)
            fence = "~~~" if "```" in body else "```"
            lines.extend([fence, *code, fence])
            code = None

    string = root.find("string")
    for p in (string if string is not None else []):
        if p.tag != "p":
            stats.unknown[f"block:{p.tag}"] += 1
            continue
        level, kinds, marker = paragraph_parts(p)
        if "codeblock" in kinds:
            if code is None:
                code = []
            code.append("".join(_text_without_attributes(p)).replace(OBJ, ""))
            continue
        close_code()
        if "table" in kinds:
            if lines and lines[-1]:
                lines.append("")
            lines.extend(conv.table(p))
            lines.append("")
            stack.clear()
            continue
        content = conv.inline(p).replace(OBJ, "").rstrip()
        if "nativeblock" in kinds:
            content = re.sub(r"\s*~~$", "", content.replace("\\~\\~", "~~")).rstrip()
            content = re.sub(r"\s*~~$", "", content)
        if "comment" in kinds:
            stats.comments_kept_as_text += 1

        heading = next((k for k in kinds if re.fullmatch(r"heading[1-6]", k)), None)
        is_list = "unorderedList" in kinds or "orderedList" in kinds
        task = _TASK.match(content.lstrip())

        if heading:
            stack.clear()
            text = content.strip()
            lines.append(("#" * int(heading[-1]) + " " + text) if text else "")
        elif "divider" in kinds:
            stack.clear()
            if lines and lines[-1]:
                lines.append("")
            lines.append("---")
        elif is_list or task:
            body = content.lstrip()
            if task:
                done = task.group(1).lower() == "x"
                body = body[task.end():]
            if "orderedList" in kinds:
                num = re.match(r"\d+", marker)
                mark = f"{num.group(0) if num else '1'}."
            else:
                mark = "-"
            if task and "orderedList" not in kinds:
                mark = "- [x]" if done else "- [ ]"
            elif task:
                mark += " [x]" if done else " [ ]"
            while stack and stack[-1][0] >= level:
                stack.pop()
            indent = stack[-1][1] if stack else 0
            line = " " * indent + mark + " " + protect_start(body)
            content_col = indent + len(mark.split(" ")[0]) + 1
            stack.append((level, content_col))
            lines.append(line.rstrip())
        elif "blockquote" in kinds:
            stack.clear()
            lines.append(("> " + protect_start(content.strip())).rstrip())
        else:
            text = content.strip()
            if text:
                lines.append(protect_start(text))
            else:
                stack.clear()
                lines.append("")
            for k in kinds:
                if k not in ("nativeblock", "comment"):
                    stats.unknown[f"tag:{k}"] += 1
    close_code()

    # Sheet-level attachments: keywords / notes are dropped; files are kept as links.
    for a in root.findall("attachment"):
        kind = a.get("type")
        if kind == "keywords":
            stats.keywords_dropped += 1
        elif kind == "file":
            path = conv.copy_media((a.text or "").strip(), "file")
            if path:
                is_image = Path(path).suffix.lower() in (".jpg", ".jpeg", ".png", ".gif", ".heic", ".webp")
                lines += ["", f"![]({path})" if is_image else f"[{Path(path).name}]({path})"]
        else:
            stats.notes_dropped += 1

    # The source escapes intraword underscores; Markdown doesn't need that (`a\_b` -> `a_b`).
    fenced = False
    for i, line in enumerate(lines):
        if re.match(r"^(```|~~~)", line):
            fenced = not fenced
        elif not fenced:
            lines[i] = _INTRAWORD_US.sub("_", line)
    while lines and not lines[-1]:
        lines.pop()
    while lines and not lines[0]:
        lines.pop(0)
    text = "\n".join(lines)
    return (text + "\n") if text else "", conv


# --------------------------------------------------------------------------
# Tree walk
# --------------------------------------------------------------------------

@dataclass
class SheetRecord:
    source: Path
    output: Path
    mtime: float
    assets: list[Path]


def read_info(group: Path) -> dict:
    info = group / "Info.ulgroup"
    if not info.is_file():
        return {}
    with open(info, "rb") as f:
        return plistlib.load(f)


def ordered_children(group: Path, info: dict) -> tuple[list[Path], list[Path]]:
    names = os.listdir(group)
    order = list(info.get("childOrder", []))
    subgroups = sorted((n for n in names if n.endswith(GROUP_SUFFIX) and (group / n).is_dir()),
                       key=lambda n: (order.index(n) if n in order else len(order), n))
    cluster_order = [s for cluster in info.get("sheetClusters", []) for s in cluster]
    sheets = sorted((n for n in names if n.endswith(SHEET_SUFFIX)),
                    key=lambda n: (cluster_order.index(n) if n in cluster_order else len(cluster_order),
                                   -(group / n / "Content.xml").stat().st_mtime if (group / n / "Content.xml").exists() else 0, n))
    return [group / n for n in subgroups], [group / n for n in sheets]


def import_group(src: Path, dst: Path, stats: Stats, records: list[SheetRecord], name_override: str | None = None,
                 taken: set[str] | None = None, flatten: bool = False) -> None:
    info = read_info(src)
    if flatten:
        out = dst
    else:
        name = name_override or clean_group_name(str(info.get("displayName", src.name.removesuffix(GROUP_SUFFIX))))
        out = dst / unique_name(taken if taken is not None else set(), name)
        stats.groups += 1
    out.mkdir(parents=True, exist_ok=True)
    local_taken: set[str] = {n.lower() for n in os.listdir(out)} | {ASSETS}
    subgroups, sheets = ordered_children(src, info)
    for g in subgroups:
        import_group(g, out, stats, records, taken=local_taken)
    taken_assets: set[str] = set()
    for s in sheets:
        if not s.is_dir() or not (s / "Content.xml").is_file():
            stats.non_sheet_entries += 1
            continue
        md, conv = convert_sheet(s, stats, out / ASSETS, taken_assets)
        base = slugify(title_from_content(md) or "untitled")
        path = out / unique_name(local_taken, base, ".md")
        with open(path, "x", encoding="utf-8") as f:  # never overwrite
            f.write(md)
        mtime = (s / "Content.xml").stat().st_mtime
        os.utime(path, (mtime, mtime))
        records.append(SheetRecord(s, path, mtime, conv.copied))
        stats.sheets += 1


# --------------------------------------------------------------------------
# Verification
# --------------------------------------------------------------------------

_WORD = re.compile(r"[^\W_]+")


def words(s: str) -> list[str]:
    return [w.lower() for w in _WORD.findall(s)]


def strip_markdown(md: str) -> str:
    s = re.sub(r"!\[[^\]]*\]\([^)]*\)", " ", md)
    s = re.sub(r"<https?://[^>\s]+>", " ", s)
    s = re.sub(r"\[[^\]]*\]\(assets/[^)]*\)", " ", s)  # attachment links the importer added
    s = re.sub(r"\[((?:\\.|[^\]\\])*)\]\((?:<[^>]*>|[^)]*)\)", r"\1", s)
    s = re.sub(r"^\s*(```|~~~).*$", "", s, flags=re.M)
    s = re.sub(r"^\s*(#{1,6}|>|[-+*]|\d+[.)])\s+(\\?\[[ xX]\\?\]\s+)?", "", s, flags=re.M)
    s = re.sub(r"^\s*\\?\[[ xX]\\?\]\s+", "", s, flags=re.M)
    s = re.sub(r"\\(.)", r"\1", s)
    return s


def reference_text(sheet: Path) -> tuple[str, str]:
    """Text.txt when the package has one, else the XML's own text (attributes excluded)."""
    txt = sheet / "Text.txt"
    if txt.is_file():
        return strip_markdown(txt.read_text(encoding="utf-8", errors="replace").replace(OBJ, "")), "text"
    root = ET.parse(sheet / "Content.xml").getroot()
    lines = []
    string = root.find("string")
    for p in (string if string is not None else []):
        lines.append("".join(t for ch in [p] for t in _text_without_attributes(_strip_tags(ch))))
    text = "\n".join(lines).replace(OBJ, "")
    text = re.sub(r"^\s*\\?\[[ xX]\\?\]\s+", "", text, flags=re.M)  # task boxes become list markers
    return re.sub(r"\\(.)", r"\1", text), "xml"


def _strip_tags(p: ET.Element) -> ET.Element:
    q = ET.Element(p.tag)
    q.text = p.text
    for ch in p:
        if ch.tag == "tags":
            q.text = (q.text or "") + (ch.tail or "")
            continue
        q.append(ch)
    return q


def match_rate(a: list[str], b: list[str]) -> float:
    if not a and not b:
        return 1.0
    sm = difflib.SequenceMatcher(None, a, b, autojunk=False)
    return 2 * sum(bl.size for bl in sm.get_matching_blocks()) / (len(a) + len(b))


def verify(records: list[SheetRecord], tree: Path, live_count: int) -> tuple[bool, list[str], list]:
    report: list[str] = []
    ok = True
    md_files = [p for p in tree.rglob("*.md")]
    report.append(f"sheets written: {len(md_files)} (source live sheets: {live_count})")
    if len(md_files) != live_count:
        ok = False
        report.append("FAIL: sheet count differs")

    rates = []
    misses = []
    by_ref = Counter()
    for r in records:
        out_words = words(strip_markdown(r.output.read_text(encoding="utf-8")))
        ref, kind = reference_text(r.source)
        by_ref[kind] += 1
        rate = match_rate(out_words, words(ref))
        rates.append(rate)
        if rate < MATCH_THRESHOLD:
            misses.append((rate, r.output.relative_to(tree), kind))
    exact = sum(1 for x in rates if x >= 0.99999)
    report.append(f"word match: {exact}/{len(rates)} exact, {len(rates) - len(misses)}/{len(rates)} >= {MATCH_THRESHOLD:.0%}, "
                  f"mean {sum(rates) / max(len(rates), 1):.4f} (reference: {by_ref['text']} Text.txt, {by_ref['xml']} XML text)")
    for rate, rel, kind in sorted(misses):
        report.append(f"  below threshold: {rate:.3f}  {rel}  [{kind}]")

    broken = 0
    for md in md_files:
        for target in re.findall(r"!?\[[^\]]*\]\((assets/[^)]+)\)", md.read_text(encoding="utf-8")):
            if not (md.parent / target).is_file():
                broken += 1
                report.append(f"  broken media link: {md.relative_to(tree)} -> {target}")
    report.append(f"media links resolving: {'all' if not broken else f'{broken} broken'}")
    if broken:
        ok = False
    return ok, report, misses


# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------

def count_live(source: Path) -> tuple[int, int, int]:
    live = trash = odd = 0
    for dirpath, dirnames, filenames in os.walk(source):
        rel = Path(dirpath).relative_to(source)
        in_trash = rel.parts[:1] == (TRASH_DIR,)
        for n in dirnames + filenames:
            if n.endswith(SHEET_SUFFIX):
                p = Path(dirpath) / n
                if in_trash:
                    trash += 1
                elif p.is_dir() and (p / "Content.xml").is_file():
                    live += 1
                else:
                    odd += 1
        dirnames[:] = [d for d in dirnames if not d.endswith(SHEET_SUFFIX)]
    return live, trash, odd


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Import a legacy Markdown XL library into plain Markdown folders for EC Pad.")
    ap.add_argument("--source", type=Path, default=DEFAULT_SOURCE, help="legacy library folder (read only)")
    ap.add_argument("--dest", type=Path, default=DEFAULT_DEST, help=f"destination folder (default {DEFAULT_DEST})")
    ap.add_argument("--force-into", type=Path, help="import into this NEW folder when the destination already exists")
    ap.add_argument("--dry-run", action="store_true", help="convert and verify in a temp folder, move nothing")
    ap.add_argument("--keep-temp", type=Path, help="with --dry-run: copy the converted tree here for inspection")
    ap.add_argument("--accept-word-misses", action="store_true",
                    help="move into place even if some sheets are under the word-match threshold")
    args = ap.parse_args(argv)

    source = args.source.expanduser()
    dest = args.dest.expanduser()
    if dest.exists():
        if not args.force_into:
            print(f"Refusing: {dest} already exists. Pass --force-into <new folder> to import elsewhere.", file=sys.stderr)
            return 2
        dest = args.force_into.expanduser()
    if dest.exists() and not args.dry_run:
        print(f"Refusing: {dest} already exists; nothing is ever overwritten.", file=sys.stderr)
        return 2
    if not (source / ROOT_GROUPS).is_dir():
        print(f"No legacy library at {source}", file=sys.stderr)
        return 2

    live, trash, odd = count_live(source)
    stats = Stats(trash_skipped=trash)
    records: list[SheetRecord] = []

    tmp_parent = Path(tempfile.mkdtemp(prefix="ecpad-import-"))
    tree = tmp_parent / dest.name
    tree.mkdir()
    import_group(source / ROOT_GROUPS, tree, stats, records, flatten=True)
    if (source / UNFILED).is_dir():
        import_group(source / UNFILED, tree, stats, records, name_override=UNFILED_NAME, taken={n.lower() for n in os.listdir(tree)})
    # Re-stamp sheet mtimes (asset copies into a folder don't touch them, but be exact).
    for r in records:
        os.utime(r.output, (r.mtime, r.mtime))

    ok, report, misses = verify(records, tree, live)
    print(f"groups imported: {stats.groups}")
    print(f"sheets imported: {stats.sheets}  (trash skipped: {stats.trash_skipped}; non-sheet entries skipped: {odd})")
    print(f"annotations dropped (text kept): {stats.annotations_dropped}; keywords dropped: {stats.keywords_dropped}; notes dropped: {stats.notes_dropped}")
    print(f"media copied: {stats.images_copied} images, {stats.videos_copied} videos, {stats.files_copied} files; missing: {stats.media_missing}")
    print(f"links without a URL kept as text: {stats.links_without_url}; highlights flattened: {stats.marks_flattened}; "
          f"comments kept as text: {stats.comments_kept_as_text}; tables: {stats.tables}")
    if stats.unknown:
        print(f"unhandled markup (kept as text): {dict(stats.unknown)}")
    print("\n".join(report))

    if misses and not args.accept_word_misses:
        ok = False
        print("Word-match misses above; rerun with --accept-word-misses once they are explained.")
    if args.dry_run:
        if args.keep_temp:
            shutil.copytree(tree, args.keep_temp.expanduser())
            print(f"converted tree copied to {args.keep_temp}")
        shutil.rmtree(tmp_parent)
        print("dry run: nothing moved")
        return 0 if ok else 1
    if not ok:
        shutil.rmtree(tmp_parent)
        print("verification failed: nothing moved", file=sys.stderr)
        return 1
    dest.parent.mkdir(parents=True, exist_ok=True)
    os.rename(tree, dest)  # one step; fails rather than overwrite if dest appeared meanwhile
    shutil.rmtree(tmp_parent, ignore_errors=True)
    print(f"moved into place: {dest}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
