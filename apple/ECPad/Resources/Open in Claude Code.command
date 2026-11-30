#!/bin/zsh -l
# EC Pad: Open in Claude Code (Mac). EC Pad stages the project folder and the library folder (one
# per line) on a private named pasteboard (never the user's clipboard, and outside the app's sandbox
# container, which macOS App Data Protection blocks other terminals from reading) and asks Knife
# Terminal to open this script, which reads and clears it and starts Claude Code in the project with
# the library readable. It ships inside the signed app and never changes: a script the sandboxed app
# writes is quarantined, and macOS won't run it.
pasteboard=${ECPAD_CLAUDE_PASTEBOARD:-}
if [[ -z $pasteboard ]]; then
  id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${0:A:h:h}/Info.plist" 2>/dev/null)
  [[ -n $id ]] && pasteboard="${id}.claude-code"
fi
project="" library=""
if [[ -n $pasteboard ]]; then
  { IFS= read -r project && IFS= read -r library } < <(
    /usr/bin/osascript -l JavaScript - "$pasteboard" <<'JXA' 2>/dev/null
ObjC.import("AppKit");
function run(argv) {
  var pb = $.NSPasteboard.pasteboardWithName($(argv[0]));
  var s = pb.stringForType($.NSPasteboardTypeString);
  pb.clearContents;
  return s.isNil() ? "" : ObjC.unwrap(s);
}
JXA
  )
fi
if [[ -z $project || -z $library ]]; then
  echo "EC Pad: no project to open. Choose Open in Claude Code on a project in EC Pad."
  exec "$SHELL" -l
fi
cd "$project" || { echo "EC Pad: the project folder is missing: $project"; exec "$SHELL" -l }
claude=""
for candidate in "$(command -v claude)" "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" \
    /opt/homebrew/bin/claude /usr/local/bin/claude "$HOME/.npm-global/bin/claude" "$HOME/.bun/bin/claude" \
    "$HOME/.volta/bin/claude"; do
  if [[ -f $candidate && -x $candidate ]]; then claude=$candidate; break; fi
done
if [[ -z $claude ]]; then
  echo "Claude Code isn't installed. Install it, then run: claude --add-dir ${(q)library}"
  exec "$SHELL" -l
fi
exec "$claude" --add-dir "$library"
