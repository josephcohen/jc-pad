import { emptyTrash } from "@/lib/library";
import { handle } from "@/lib/http";

/** DELETE empties the Trash. This is the only permanent delete in the app. */
export async function DELETE() {
  return handle(() => emptyTrash());
}
