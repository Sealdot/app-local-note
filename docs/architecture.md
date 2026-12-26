# Architecture

## Product shape

Local Note is a menu bar utility, not a document suite. The process uses an
`NSStatusItem` and an `NSPopover`; the app has no Dock icon and creates no main
window. SwiftUI renders the small popover while AppKit owns the application
lifecycle.

## Component boundaries

```text
StatusItem / Popover
        |
        v
DailyOutlineView <-> AppModel <-> AppearancePreferences
        |               |                 |
        v               v                 v
DayFileStore       SyncCoordinator    UserDefaults
  JSON/day          |          |
                    v          v
                 Keychain   NotionClient
```

### Domain

`DayDocument` contains an ordered, flat pre-order list of `OutlineItem` values.
Each item stores its depth explicitly. This avoids retaining a graph of child
objects and makes encoding, keyboard reordering, and Markdown conversion
linear in the number of visible rows.

### Persistence

Documents are stored under Application Support as one file per day:

```text
LocalNote/days/2026-08-13.json
LocalNote/sync/2026-08-13.json
```

Reading an existing day must succeed before it can be edited or synchronized.
An unreadable day is distinct from a missing file. Untouched days are never
flushed. Failed writes retain the draft and block date changes and normal quit.
Only the selected day is retained. Writes use a temporary file followed by an
atomic replacement. Historical growth therefore affects disk usage but not
steady-state memory.

### Notion synchronization

The MVP synchronizes one day to one configured Notion page using the enhanced
Markdown API. Draft values never authorize a request. Enabling binds consent to the saved
page and Keychain credential. A sync snapshot records the last common
Markdown for that page, day and local file. A newly created local day gets a
fresh file ID, stored in the JSON and its subsequent sync snapshot. An older
snapshot cannot authorize an overwrite after file loss, even when the new day
was edited offline, saved and reopened before syncing. Existing days without
an ID remain readable. The ID is local metadata and is never sent to Notion.
Before pushing, the coordinator fetches the remote document:

1. remote equals the base: push local content;
2. local equals the base: accept the remote content;
3. both changed: stop and expose a conflict instead of overwriting either side.

A missing or empty remote section cannot silently clear nonempty local notes.
That case requires explicit conflict resolution even when the local day matches
the snapshot.

The conflict footer asks which version to keep and confirms the date and
direction. A fresh read is checked against the current request and document
revision. Both the local day and the remote date section are backed up in
`backups/conflicts/` before the resolution proceeds. Late responses cannot
replace newer edits or act on a disabled configuration.

The API write uses full-page Markdown replacement, even though the local
decision and replacement logic operate on the selected date section. Edits to
other sections made between the remote read and write are not protected by a
transactional merge. Use a dedicated page and keep a backup when trying sync.

If Notion reports a truncated Markdown response, synchronization stops before
any PATCH. Replacing a page from a partial response could otherwise erase
content that was not returned by the API.

Once enabled, automatic work is event driven by application launch, opening the popover,
local edits after a debounce, manual refresh, and network restoration. There
is no recurring polling timer. A fully quit application synchronizes on its
next launch.

### Secrets

The Notion token is stored as a generic password in macOS Keychain. Page IDs
and preferences may use `UserDefaults`; note content and tokens may not.

### Appearance

Appearance preferences are local, lightweight values stored in `UserDefaults`.
`LocalNoteTheme` resolves the selected theme, light/dark mode, and accent into
semantic colors for backgrounds, text, separators, controls, and the calendar
activity ramp. SwiftUI views consume the resolved theme directly; the AppKit
outline editor receives matching text and insertion-point colors explicitly.
No theme value is written to daily documents or synchronized to Notion.

## Performance budgets

These are engineering targets, not platform guarantees:

- idle CPU: effectively zero, with no application-owned repeating timer;
- loaded documents: one by default;
- popover width: 440 points, virtualized scrolling for long days;
- network payload: full page Markdown, with the selected date section replaced;
- saves: 350 ms debounce and atomic file replacement;
- sync: 3 second debounce and at most one in-flight request;
- external runtime dependencies: zero.

The app must not retain URL responses, historical documents, or finished sync
tasks after completion.
