import { createGroup, renameGroup, trashGroup } from "@/lib/library";
import { body, handle, optStr, str } from "@/lib/http";

/** POST { parent?, name } creates a group (folder). */
export async function POST(request: Request) {
  const b = await body(request);
  return handle(async () => ({ path: await createGroup(optStr(b.parent) ?? "", str(b.name, "name")) }));
}

/** PATCH { path, name } renames a group. */
export async function PATCH(request: Request) {
  const b = await body(request);
  return handle(async () => ({ path: await renameGroup(str(b.path, "path"), str(b.name, "name")) }));
}

/** DELETE ?path=<group> moves the whole group to Trash. */
export async function DELETE(request: Request) {
  const path = new URL(request.url).searchParams.get("path");
  return handle(async () => ({ trashed: await trashGroup(str(path, "path")) }));
}
