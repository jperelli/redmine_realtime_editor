# Changelog

## v0.2.3 - 2026-12-09

### Fixes

- Wiki: "Edit this section" now shares the page's collaborative document (`wiki:<project>:<Title>`) by slicing the section range with Yjs relative positions, instead of using a separate per-section document (reported by Damduck Yu). Users editing a section and users editing the full page now see each other's presence, edits, and carets live; saving a section updates `section_hash` for peers so both can save without a stale-section conflict; and section edits are immediately present when opening full-page "Edit" even while another user still has "Edit" open.

## v0.2.2 - 2026-10-22

### Fixes

- Wiki: after a save made from another form of the same page (typically "Edit this section", also the API), opening the editor showed a shared draft that predated that save instead of the saved text, so the section edit was visible on the page but missing in edit mode (reported by Damduck Yu). Drafts of issue descriptions and wiki pages are now dropped, like the issue field map already was, when the record moved on without a collaborative save and nobody holds the draft any more; editors still writing keep theirs (Redmine's conflict check covers their save).
- The plain-textarea session that the Monaco Editor plugin replaces on page load left its presence row behind for 45 seconds (its first sync was still in flight when it was stopped, so it never sent `leave`), which kept abandoned drafts alive for that long.

## v0.2.1 - 2026-10-12

### Fixes

- Monaco Editor fullscreen mode no longer ends the collaborative session: the fullscreen wrapper is `position: fixed`, which the visibility check (based on `offsetParent`) mistook for a hidden editor, so after three seconds in fullscreen the session was dropped, edits made in fullscreen (typing, table builder updates) stayed local and were discarded when the session reconnected on exit.

## v0.2.0 - 2026-09-11

### Features

- Support for the [Monaco Editor plugin](https://github.com/ochipin/redmine_monaco_editor): when it replaces a textarea the session binds to the Monaco model (local edits, remote edits applied as model edits, remote carets and selections as decorations, read-only lock after a shared comment is posted). Users on Monaco and on the plain textarea co-edit the same text. Undo/redo in Monaco (shortcuts, command palette, API) go through a Yjs `UndoManager`, so they only revert the user's own edits and never the other users' text.

## v0.1.0 - 2026-09-09

### Features

- Collaborative real-time editing (Yjs CRDT) of issue descriptions, issue notes, edited journal notes and wiki pages
- Transport over plain HTTP polling to the Redmine app itself, optional long polling; no websocket server or infrastructure change
- Every other field of the issue edit form (status, assignee, dates, custom fields...) is shared as well: remote changes are applied to the native controls with a "changed by" mark, and survive Redmine's own form refresh (an open description textarea is reopened after it)
- Remote carets and selections of the other editors drawn over the textarea, one colour per user with a name label
- Presence bar under each shared textarea: who else is editing, who is typing, live/offline state
- Shared drafts survive a page reload for a configurable time and are discarded after everybody leaves
- Saving from a co-edited issue form or wiki page does not trigger Redmine's stale-object conflict for the other editors; changes made outside a collaborative form still do
- New comments private (default, presence only) or shared; when a shared comment is posted the other editors get a banner naming the author and the notes box is locked until they reload
- Plugin settings: fields to share, notes mode, poll periods, long polling hold, draft lifetime, compaction threshold
