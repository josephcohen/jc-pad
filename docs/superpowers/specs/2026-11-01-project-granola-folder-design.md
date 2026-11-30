# Link a Granola folder to a project

The owner requested a project-level Granola folder link that adds existing notes and continues adding new notes. Deliver this in native EC Pad on Mac, iPhone and iPad, using the existing Granola key and meeting importer.

## Behavior

- Project + gains **Link Granola Folder…**. A searchable picker lists folders from Granola, including loading, empty, missing-key, error and retry states. Choosing a folder saves the connection and starts a complete initial import.
- Each project links one folder. The connection can be changed; already added notes remain. Several projects may link the same Granola folder without creating extra note files.
- A quiet source/status line identifies the linked folder. Project actions provide Sync Now, Change Folder and Unlink. Unlink stops future additions and preserves notes and project entries already added.
- Fetch all pages without a creation-date cutoff, so older notes and notes filed into the folder later are included. Include child folders, matching Granola's folder filter. Repeat during normal app sync and foreground/refresh opportunities, throttled to the existing 15-minute sync interval. A manual Sync Now bypasses the throttle.
- Existing imported notes are linked by their existing paths and are never rewritten by this feature. New notes use the existing meeting materializer and shared meeting index. Existing labels, chosen sections, tags and handwritten project text remain intact.
- Remember successfully handled Granola note IDs per connection. A manually removed item stays removed on later polls. Do not restore deleted or trashed imports. Failed or downloading notes remain eligible for retry.

## Persistence and safety

Store the folder ID, display name, connection revision, enabled flag and sorted handled-note IDs plus fallback removed paths in one JSON HTML comment in the project's own `project.md` index. This is EC Pad metadata, never a writer's note. Exclude the comment from project descriptions and material. Preserve unrelated text, make repeated writes idempotent, and use the existing coordinated project-file update path. Keeping a disabled connection records an intentional unlink and preserves its history if the same folder is relinked. Removed paths bridge a device whose shared identity metadata has not yet arrived, and follow ordinary note moves.

The current Therapy catch-up behavior remains for legacy projects without this setting. An explicit setting, including a disabled setting, takes precedence so it cannot undo a user's unlink or manual removals.

Every request that lists candidates carries the selected `folder_id`; only IDs returned by that filtered listing enter the importer. Do not change the global Granola allow-list. Reuse account API pagination and shared-note identity. The official [List Notes reference](https://docs.granola.ai/api-reference/list-notes) specifies that the filter includes child folders and supports cursor pagination without requiring a date cutoff. No server, webhook or additional credentials are required.

Backfills take the same write lease as ordinary Granola sync. Ordinary sync consults shared moved paths before declaring a file deleted, avoids duplicate legacy rendering of shared notes, and leaves never-written pending entries retryable. Jobs are keyed by project, library root and connection revision. Before each import or write, recheck the same library, active connection, current job and background-work policy. Cancel on unlink/change, and reject stale work after a library switch or project deletion. Merge handled IDs into the latest coordinated index text alongside the corresponding entry; never replace concurrent additions with an older snapshot. Mac background policy continues while locked; iOS follows its existing unlocked/foreground policy. Do not overwrite edited notes or iCloud placeholders.

Connection-history writes reuse the note-card catalog. Its cache tracks card facts rather than unrelated project bookkeeping; scoped list membership still invalidates when a project gains or loses a note. Keep the existing performance budgets.

## Structure

- `ProjectGranolaFolder.swift`: pure setting codec and index updates.
- `ProjectGranolaFolderSync.swift`: observable per-project job scheduling/status, cancellation and import orchestration, with a focused AppModel extension.
- `GranolaController`: expose folder loading and all-pages folder-filtered meeting listing, reusing the existing client and error handling.
- `AppModel`: hold the coordinator, integrate lifecycle triggers and expose the narrow existing project-update/materialization seams needed by the extension. Existing materialization gets an explicit background option and continuation guard, leaving ordinary picker behavior unchanged.
- `ProjectGranolaFolderPicker.swift`: folder picker, source/status row and reusable connection menu. Integrate into shared project +, project actions and ContentView sheets.

## Verification

Use only temporary libraries and MockGranolaProtocol responses. Prove complete backfill (including old notes and pagination), subsequent arrivals, deduplication, reuse of existing note bytes, manual removal, tombstones, retry/error behavior, malformed settings, disabled Therapy override, unlink/change/library-switch races, shared-source projects and background lock policy. Render picker/status views offscreen in light and dark. Run XcodeGen, macOS build, iPhone Simulator build and the complete standalone macOS suite with zero compiler warnings. Package signed build 117 and push the verified source. Do not inspect owner note contents or drive the desktop. Build 116 was explicitly authorized and has already been installed and reopened; do not assume that authorizes closing the owner's new session for build 117.

## Alternatives considered

A one-time folder import would not add future notes. Reusing the global folder allow-list would import notes but would not connect them to a particular project or preserve a project's explicit removals. A persistent project connection satisfies both requested behaviors without changing account-wide settings.
