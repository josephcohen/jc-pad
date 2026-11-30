import { search } from "@/lib/library";
import { handle } from "@/lib/http";

/** GET ?q=<text> searches every sheet outside Trash. */
export async function GET(request: Request) {
  const q = new URL(request.url).searchParams.get("q") ?? "";
  return handle(() => search(q));
}
