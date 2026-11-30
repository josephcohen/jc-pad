"use client";

import { useEffect, useLayoutEffect, useRef } from "react";

export interface MenuItem {
  label: string;
  onSelect(): void;
  danger?: boolean;
  disabled?: boolean;
}

export interface MenuRequest {
  x: number;
  y: number;
  items: MenuItem[];
}

/** Floating menu used for right-click and hover "…" menus. */
export function ContextMenu({ menu, onClose }: { menu: MenuRequest; onClose(): void }) {
  const ref = useRef<HTMLDivElement>(null);

  // Keep the menu inside the viewport.
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const r = el.getBoundingClientRect();
    el.style.left = `${Math.min(menu.x, window.innerWidth - r.width - 8)}px`;
    el.style.top = `${Math.min(menu.y, window.innerHeight - r.height - 8)}px`;
    el.querySelector<HTMLButtonElement>("button:not(:disabled)")?.focus();
  }, [menu]);

  useEffect(() => {
    const down = (e: MouseEvent) => {
      if (!ref.current?.contains(e.target as Node)) onClose();
    };
    const key = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
    };
    window.addEventListener("mousedown", down);
    window.addEventListener("keydown", key);
    window.addEventListener("resize", onClose);
    window.addEventListener("blur", onClose);
    return () => {
      window.removeEventListener("mousedown", down);
      window.removeEventListener("keydown", key);
      window.removeEventListener("resize", onClose);
      window.removeEventListener("blur", onClose);
    };
  }, [onClose]);

  return (
    <div
      ref={ref}
      role="menu"
      className="fixed z-50 min-w-44 rounded-(--radius-md) bg-menu p-(--space-2) text-ui text-menu-fg shadow-(--menu-shadow)"
      style={{ left: menu.x, top: menu.y }}
      onContextMenu={(e) => e.preventDefault()}
    >
      {menu.items.map((item) => (
        <button
          key={item.label}
          role="menuitem"
          disabled={item.disabled}
          className={`block w-full rounded-(--radius-sm) px-(--space-4) py-(--space-2) text-left outline-none hover:bg-menu-hover focus:bg-menu-hover disabled:opacity-40 ${item.danger ? "text-menu-danger" : ""}`}
          onClick={() => {
            onClose();
            item.onSelect();
          }}
        >
          {item.label}
        </button>
      ))}
    </div>
  );
}
