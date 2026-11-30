import "server-only";
import { LibraryError } from "./library";

/** Wrap a route handler body: maps LibraryError to its status, anything else to 500. */
export async function handle(fn: () => Promise<unknown>): Promise<Response> {
  try {
    const data = await fn();
    return Response.json(data ?? { ok: true }, { headers: { "Cache-Control": "no-store" } });
  } catch (e) {
    if (e instanceof LibraryError) return Response.json({ error: e.message }, { status: e.status });
    console.error(e);
    return Response.json({ error: "Internal error" }, { status: 500 });
  }
}

/** Parse a JSON body into a plain object (empty object on failure). */
export async function body(req: Request): Promise<Record<string, unknown>> {
  try {
    const b: unknown = await req.json();
    return b && typeof b === "object" && !Array.isArray(b) ? (b as Record<string, unknown>) : {};
  } catch {
    return {};
  }
}

export function str(v: unknown, name: string): string {
  if (typeof v !== "string") throw new LibraryError(`"${name}" must be a string`);
  return v;
}

export function optStr(v: unknown): string | undefined {
  return typeof v === "string" ? v : undefined;
}
