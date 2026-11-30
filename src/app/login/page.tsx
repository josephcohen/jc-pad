import type { Metadata } from "next";

export const metadata: Metadata = { title: "Sign in · EC Pad" };

export default async function LoginPage({ searchParams }: PageProps<"/login">) {
  const params = await searchParams;
  const next = typeof params.next === "string" ? params.next : "/";
  const failed = params.error !== undefined;

  return (
    <main className="flex h-dvh items-center justify-center bg-library px-(--space-5)">
      <form
        method="post"
        action="/api/login"
        className="w-[320px] max-w-full rounded-(--radius-lg) bg-editor p-(--space-7) text-editor-fg shadow-(--menu-shadow)"
      >
        <h1 className="mb-(--space-5) font-serif text-[1.4em]">EC Pad</h1>
        <input type="hidden" name="next" value={next} />
        <label className="mb-(--space-2) block text-ui-sm text-list-muted" htmlFor="password">
          Password
        </label>
        <input
          id="password"
          name="password"
          type="password"
          autoFocus
          required
          autoComplete="current-password"
          className="mb-(--space-4) w-full rounded-(--radius-sm) border border-input-border bg-input px-(--space-3) py-(--space-2) text-input-fg outline-none focus:border-accent"
        />
        {failed && <p className="mb-(--space-4) text-ui-sm text-menu-danger">Wrong password.</p>}
        <button
          type="submit"
          className="w-full rounded-(--radius-sm) bg-accent py-(--space-2) font-(--ui-weight-strong) text-accent-fg"
        >
          Sign in
        </button>
      </form>
    </main>
  );
}
