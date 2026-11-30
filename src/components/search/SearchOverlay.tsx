"use client";

import { useEffect, useRef, useState } from "react";
import { SearchIcon } from "@/components/ui/icons";
import { api } from "@/lib/api";
import { relativeTime } from "@/lib/text";
import type { SearchHit } from "@/lib/types";

/** Cmd+Shift+F: search across every sheet in the library. */
export function SearchOverlay({ onClose, onOpen }: { onClose(): void; onOpen(hit: SearchHit): void }) {
  const [query, setQuery] = useState("");
  const [hits, setHits] = useState<SearchHit[]>([]);
  const [active, setActive] = useState(0);
  const token = useRef(0);

  useEffect(() => {
    const t = ++token.current;
    const id = window.setTimeout(
      () => {
        const q = query.trim();
        (q ? api.search(q) : Promise.resolve<SearchHit[]>([]))
          .then((h) => {
            if (t !== token.current) return;
            setHits(h);
            setActive(0);
          })
          .catch(() => undefined);
      },
      query ? 150 : 0,
    );
    return () => window.clearTimeout(id);
  }, [query]);

  const pick = (h: SearchHit | undefined) => {
    if (!h) return;
    onClose();
    onOpen(h);
  };

  return (
    <div
      className="fixed inset-0 z-40 flex items-start justify-center bg-overlay pt-[12vh]"
      onMouseDown={(e) => e.target === e.currentTarget && onClose()}
    >
      <div className="flex max-h-[70vh] w-[600px] max-w-[calc(100vw-32px)] flex-col overflow-hidden rounded-(--radius-lg) bg-menu text-menu-fg shadow-(--menu-shadow)">
        <label className="flex items-center gap-(--space-3) border-b border-line px-(--space-5)">
          <SearchIcon className="shrink-0 text-list-muted" />
          <input
            autoFocus
            value={query}
            placeholder="Search all sheets"
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Escape") onClose();
              else if (e.key === "ArrowDown") {
                e.preventDefault();
                setActive((a) => Math.min(a + 1, hits.length - 1));
              } else if (e.key === "ArrowUp") {
                e.preventDefault();
                setActive((a) => Math.max(a - 1, 0));
              } else if (e.key === "Enter") pick(hits[active]);
            }}
            className="h-12 min-w-0 flex-1 bg-transparent text-ui-title outline-none"
          />
        </label>
        <ul className="min-h-0 overflow-y-auto">
          {query.trim() && hits.length === 0 && (
            <li className="px-(--space-5) py-(--space-5) text-list-muted">No results</li>
          )}
          {hits.map((h, i) => (
            <li
              key={h.path}
              onMouseEnter={() => setActive(i)}
              onClick={() => pick(h)}
              className={`cursor-default px-(--space-5) py-(--space-4) ${i === active ? "bg-menu-hover" : ""}`}
            >
              <div className="flex items-baseline gap-(--space-3)">
                <span className="min-w-0 flex-1 truncate font-(--ui-weight-strong)">{h.title}</span>
                <span className="shrink-0 text-ui-sm text-list-muted">
                  {h.group || "Inbox"} · {relativeTime(h.mtime)}
                </span>
              </div>
              <p className="mt-(--space-1) line-clamp-2 text-ui text-list-muted">{h.snippet}</p>
            </li>
          ))}
        </ul>
      </div>
    </div>
  );
}
