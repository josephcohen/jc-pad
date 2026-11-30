import { getTree } from "@/lib/library";
import { handle } from "@/lib/http";

// Route handlers are uncached by default in Next 16; no segment config needed.
export async function GET() {
  return handle(() => getTree());
}
