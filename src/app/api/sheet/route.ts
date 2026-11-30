import {
  createSheet,
  duplicateSheet,
  listSheets,
  readSheet,
  renameSheet,
  trashSheet,
  writeSheet,
} from "@/lib/library";
import { body, handle, optStr, str } from "@/lib/http";

/** GET ?path=<sheet> reads one sheet; GET ?group=<group>[&q=] lists a group's sheets. */
export async function GET(request: Request) {
  const params = new URL(request.url).searchParams;
  return handle(async () => {
    const path = params.get("path");
    if (path !== null) return readSheet(path);
    return listSheets(params.get("group") ?? "", params.get("q") ?? "");
  });
}

/** POST { group, content?, title? } creates; POST { duplicate: path } duplicates. */
export async function POST(request: Request) {
  const b = await body(request);
  return handle(() =>
    typeof b.duplicate === "string"
      ? duplicateSheet(b.duplicate)
      : createSheet(optStr(b.group) ?? "", optStr(b.content) ?? "", optStr(b.title)),
  );
}

/** PUT { path, content } saves; PUT { path, title } renames. Returns the (possibly new) sheet. */
export async function PUT(request: Request) {
  const b = await body(request);
  return handle(() => {
    const path = str(b.path, "path");
    if (typeof b.title === "string") return renameSheet(path, b.title);
    return writeSheet(path, str(b.content, "content"));
  });
}

/** DELETE ?path=<sheet> moves the sheet to Trash. */
export async function DELETE(request: Request) {
  const path = new URL(request.url).searchParams.get("path");
  return handle(async () => ({ trashed: await trashSheet(str(path, "path")) }));
}
