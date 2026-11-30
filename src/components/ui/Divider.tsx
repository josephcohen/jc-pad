"use client";

import type { PointerEvent as ReactPointerEvent } from "react";

function cssPx(name: string, fallback: number): number {
  const v = parseFloat(getComputedStyle(document.documentElement).getPropertyValue(name));
  return Number.isFinite(v) ? v : fallback;
}

interface DividerProps {
  /** CSS var names for the pane's min/max width (from theme.css). */
  minVar: string;
  maxVar: string;
  onResize(width: number): void;
  /** Double-click resets to the token default. */
  onReset(): void;
}

/** Drag handle on the right edge of a pane. Resizes its previous sibling. */
export function Divider({ minVar, maxVar, onResize, onReset }: DividerProps) {
  const start = (e: ReactPointerEvent<HTMLDivElement>) => {
    const pane = e.currentTarget.previousElementSibling as HTMLElement | null;
    if (!pane) return;
    e.preventDefault();
    const startX = e.clientX;
    const startW = pane.getBoundingClientRect().width;
    const min = cssPx(minVar, 120);
    const max = cssPx(maxVar, 600);
    const move = (ev: PointerEvent) => onResize(Math.round(Math.min(max, Math.max(min, startW + ev.clientX - startX))));
    const up = () => {
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", up);
      document.body.style.cursor = "";
      document.body.style.userSelect = "";
    };
    document.body.style.cursor = "col-resize";
    document.body.style.userSelect = "none";
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", up);
  };

  return (
    <div
      role="separator"
      aria-orientation="vertical"
      onPointerDown={start}
      onDoubleClick={onReset}
      className="group relative z-10 -mx-[calc(var(--divider-hit)/2)] w-(--divider-hit) shrink-0 cursor-col-resize"
    >
      <div className="mx-auto h-full w-px bg-(--divider) transition-colors group-hover:bg-(--divider-active) group-active:bg-(--divider-active)" />
    </div>
  );
}
