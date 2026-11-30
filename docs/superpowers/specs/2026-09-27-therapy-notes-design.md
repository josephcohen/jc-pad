# Therapy Notes

The user wants Granola therapy transcripts collected in one EC Pad note called
**Therapy Notes**. Dating extraction should separately consume Granola and the
user's journal; the journal's exact location is being clarified. This spec covers
the independently deliverable transcript collection.

## Behavior

Select the therapy source folder in EC Pad's Granola settings. It is an explicit
folder ID, not a guess based on meeting titles. Selecting it authorizes importing
that folder's transcripts even if the general Include Transcripts toggle is off.
The existing folder imports continue to work for other selected folders.

Create `therapy-notes.md` in the library root on the first available transcript,
with `# Therapy Notes` followed by dated session headings, a Granola source link,
and speaker paragraphs containing the full transcript. Append later sessions to
the end; never rewrite previously imported sessions or the user's additions.
Import each Granola meeting once, and do not mark empty transcripts as imported.
The normal 60-day lookback applies to automatic sync; historical backfill is not
part of this change.

Persist imported meeting IDs separately from the Markdown, in the library's
Application Support ledger. Before each write, persist a pending operation with
the meeting ID and hashes of the previous and intended file contents (nil previous
hash means initial creation). After writing, commit the imported ID. On restart,
the intended hash means finish the commit; the previous hash means retry the write;
any other content means stop and report a recovery conflict without changing the
file. This also recovers first creation without treating it as an unrelated file.
Include the source link when Granola supplies one; IDs remain in the ledger and
deduplication never depends on optional links. If the collection is deleted after a
successful import, stop appending and surface an error instead of recreating it.
If a file already exists at the intended path before the collector creates it,
report a collision and leave it untouched.

Do not route these therapy sessions to individual Granola files as well. Existing
individual imports are preserved. Enabling the collection must revisit relevant
notes even if the individual-file ledger already marks them unchanged or edited.
The collection and its deduplication state must be scoped to the chosen library.

## Integration and concurrency

The Mac's existing Granola sync lifecycle runs the collector. iOS reads the shared
Markdown. A LibraryStore method performs each read–modify–write in one coordinated
writing scope, using create-only behavior if the file was absent. Persist pending
intent within that scope before the write. Defer a collection write
while that note is open in the editor, preventing an autosave from racing an
append; check the current open note on the main actor immediately before the
synchronous coordinated append, after all network awaits. The next sync after
closing it retries. Validate folder membership before
fetching transcripts. Never log note contents or credentials.

## Validation

Use synthetic notes and temporary libraries only. Cover formatting, multiple
sessions, duplicate/retry recovery, empty transcripts, existing-file collisions,
deleted collections, edited collection preservation, source-folder filtering,
enabling collection after prior individual imports, and open-note deferral.
Regenerate Xcode, build macOS and iOS Simulator, and run all macOS tests with no
compiler warnings. Do not operate the desktop or read the real writing library.
