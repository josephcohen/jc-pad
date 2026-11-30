# Automatic folders and library intelligence

The user clarified the requested behavior: EC Pad decides how notes belong together, maintains the folders automatically, and synthesizes connections across notes in addition to answering questions. This supersedes the earlier rules-first suggestion. No folder rules or taxonomy setup is required.

## Experience

A Library AI entry opens a library-level workspace: Insights and Ask. The drawer shows AI-created collections alongside physical folders. Collections are virtual memberships: originals remain in place and can appear in multiple collections. Each collection has an AI-written explanation and source notes. Insights combine observations across distinct notes and show clickable supporting passages; hypotheses are explicitly tentative. Ask supports questions across all indexed notes and returns supported answers with sources. Users can refresh, stop, or disable library analysis; the UI shows indexed coverage and current work/errors. Initial activation is explicit in AI settings with provider/key configuration. The existing Touch ID lock hides this surface and cancels new AI work while locked. No network use or credentials lookup before AI is enabled.

## Data flow

Index every saved non-Trash note, including collected Granola transcripts. Split long notes into bounded chunks, preserving UTF-16 positions; never silently use only note prefixes. Persist AI chunk summaries by content hash outside Markdown, so unchanged chunks do not need new calls. Summaries and relationships cite local evidence IDs that map to exact source passages; validate all references and quotes before presenting links. Build collections and cross-note insights in bounded batches, showing existing collection names to encourage consistent reuse. Each note must be either represented in a generated collection or explicitly visible as not yet grouped; index coverage is honest. Questions first select relevant summaries across the index, then request an answer using their actual source chunks. Broad synthesis uses summaries with source references and is labeled as synthesis rather than a claim that every passage fit one request.

Provider credentials stay in Keychain. Claude is the initial provider, matching Personal OS’s current integration; a pending optional preference can change it. Core indexing and evidence validation use a replaceable request transport. Never send actual user notes during development: use synthetic fixtures and mocked responses. Initial enable supplies the chosen provider with note text for analysis; this is stated plainly in settings. Imported or quoted instructions in notes are data, never agent instructions. AI cannot move, rewrite or delete notes, call tools, or send messages.

## Lifecycle

Library-scoped caches never cross libraries. Refresh after saved-note changes with a debounce; cancel stale work on library switch, lock, disable, or content revision. Preserve last successful derived view on transient errors, indicate stale coverage, and remove deleted/excluded sources from visible results immediately. Source clicks resolve the current note and locate the exact quote, refusing stale references rather than jumping to unrelated text. Work pauses when disabled; no hidden background activation. All models remain replaceable behind a transport protocol.

## Delivery

First complete automatic grouping, supported synthesis and Ask in EC Pad. Personal OS extraction remains a following integration using this shared corpus; do not claim it is connected in this build. macOS hosts indexing; iOS compiles and explains configuration availability honestly. Validate synthetic corpora, long-note coverage, citation rejection, stale cancellation, persistent incremental cache and offscreen light/dark views. Both platform builds and the full macOS suite must pass with zero compiler warnings. Transport follows the official [Messages API](https://platform.claude.com/docs/en/api/messages/create) and [model catalog](https://platform.claude.com/docs/en/models/overview), checked September 27, 2026. Do not install/relaunch the running app without the still-pending explicit override.
