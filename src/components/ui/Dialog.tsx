"use client";

import { useCallback, useState, type FormEvent } from "react";

interface PromptOptions {
  title: string;
  initial?: string;
  placeholder?: string;
  confirmLabel?: string;
}

interface ConfirmOptions {
  title: string;
  message?: string;
  confirmLabel?: string;
  danger?: boolean;
}

type Request =
  | ({ kind: "prompt"; resolve(v: string | null): void } & PromptOptions)
  | ({ kind: "confirm"; resolve(v: boolean): void } & ConfirmOptions);

/** Promise-based prompt/confirm dialogs: `const name = await dialogs.prompt({...})`. */
export function useDialogs() {
  const [request, setRequest] = useState<Request | null>(null);

  const prompt = useCallback(
    (o: PromptOptions) => new Promise<string | null>((resolve) => setRequest({ kind: "prompt", resolve, ...o })),
    [],
  );
  const confirm = useCallback(
    (o: ConfirmOptions) => new Promise<boolean>((resolve) => setRequest({ kind: "confirm", resolve, ...o })),
    [],
  );

  const element = request ? (
    <Dialog
      key={request.title + (request.kind === "prompt" ? request.initial ?? "" : "")}
      request={request}
      onDone={() => setRequest(null)}
    />
  ) : null;

  return { element, prompt, confirm };
}

function Dialog({ request, onDone }: { request: Request; onDone(): void }) {
  const [value, setValue] = useState(request.kind === "prompt" ? request.initial ?? "" : "");

  const cancel = () => {
    if (request.kind === "prompt") request.resolve(null);
    else request.resolve(false);
    onDone();
  };
  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (request.kind === "prompt") {
      if (!value.trim()) return;
      request.resolve(value.trim());
    } else {
      request.resolve(true);
    }
    onDone();
  };

  const danger = request.kind === "confirm" && request.danger;

  return (
    <div
      className="fixed inset-0 z-50 flex items-start justify-center bg-overlay pt-[18vh]"
      onMouseDown={(e) => e.target === e.currentTarget && cancel()}
      onKeyDown={(e) => e.key === "Escape" && cancel()}
    >
      <form
        onSubmit={submit}
        className="w-[360px] max-w-[calc(100vw-32px)] rounded-(--radius-lg) bg-menu p-(--space-6) text-ui text-menu-fg shadow-(--menu-shadow)"
      >
        <h2 className="mb-(--space-4) text-ui-title font-(--ui-weight-strong)">{request.title}</h2>
        {request.kind === "confirm" && request.message && (
          <p className="mb-(--space-5) text-list-muted">{request.message}</p>
        )}
        {request.kind === "prompt" && (
          <input
            autoFocus
            value={value}
            placeholder={request.placeholder}
            onChange={(e) => setValue(e.target.value)}
            onFocus={(e) => e.target.select()}
            className="mb-(--space-5) w-full rounded-(--radius-sm) border border-input-border bg-input px-(--space-3) py-(--space-2) text-input-fg outline-none focus:border-accent"
          />
        )}
        <div className="flex justify-end gap-(--space-3)">
          <button
            type="button"
            onClick={cancel}
            className="rounded-(--radius-sm) px-(--space-4) py-(--space-2) hover:bg-list-hover"
          >
            Cancel
          </button>
          <button
            type="submit"
            autoFocus={request.kind === "confirm"}
            className={`rounded-(--radius-sm) px-(--space-4) py-(--space-2) font-(--ui-weight-strong) ${danger ? "bg-menu-danger text-menu" : "bg-accent text-accent-fg"}`}
          >
            {request.confirmLabel ?? "OK"}
          </button>
        </div>
      </form>
    </div>
  );
}
