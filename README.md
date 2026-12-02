# Character Tracker — KOReader Plugin

Track characters, locations, factions, aliases, notes and directed relationships
while reading, per book or across a series. Uses native KOReader menus and sheets.

## Installation

Copy **only** `charactertracker.koplugin/` into your KOReader plugins directory:

```text
<koreader>/plugins/charactertracker.koplugin/
```

Restart KOReader and open a book. Tests, documentation and CI files are not needed
on the device. The plugin uses KOReader's bundled dependencies; install no extra
Lua or Python packages into the plugin directory. Lua 5.1 and LuaJIT are the
target runtimes. See [testing and device limits](tests/README.md).

## Adding and finding objects

- Select a name in the book and tap **Character** in the highlight popup.
  An unknown, non-empty selection **immediately creates a character** and opens
  its sheet; there is no name-confirmation or initial-note dialog on this path.
  A unique existing name/alias opens its object; ambiguous matches show a typed
  chooser rather than selecting arbitrarily. Highlight lookup includes all types.
- Alternatively, use **Tools → Character Tracker → Add character**, **Add location**
  or **Add faction** to enter a name and optional note. The default type is
  `character`; the other two commands explicitly choose another type.
- **Object list** opens three text tabs: **Characters**, **Locations** and
  **Factions**, with Characters selected each time the list opens. Each tab keeps
  the usual sorting; empty tabs remain accessible. Tap an object for its sheet.
  Names and aliases use KOReader's Unicode-aware lowercase comparison. Different
  types can share a name; ambiguous same-type matches are not silently merged.

Selected text is used as a name only: the plugin does **not** create a persistent
highlight/position anchor, link notes to a passage, index book text, automatically
underline names, or provide jump-to-passage navigation.

## Object sheets

Manage aliases, notes, a 0–5 rating (0 = unrated), role, rename and deletion.
Per-book **Display settings** hide fields without removing their data.
Open lists and sheets refresh after changes; removed-object sheets close.

- **Nature** changes the type in **one tap**, cycling
  `character → location → faction → character`. IDs, names, notes, roles, ratings
  and existing relationships are retained; changing type does not merge namesakes.
- **Merge** lists other objects **of the same type**, sorted by name, then asks
  for confirmation. The sheet's object survives with its **ID, primary name and
  type unchanged**. The absorbed primary name and aliases become deduplicated
  aliases. Distinct notes survive; the higher rating wins. An empty role is filled
  from the absorbed object; conflicting non-empty roles and other conflicting
  user metadata are preserved in notes.
  Incoming/outgoing links are redirected, duplicates and merge-created self-links
  removed. Unresolved links remain visible; ambiguous identity is rejected rather
  than guessed. The absorbed object is then removed. Back up before merging: there
  is no dedicated undo action.

## Relationships and navigation

Create predefined or custom directed links between characters, locations and
factions. A faction can be linked to a location as **Present in**. The manager
and sheet distinguish outgoing (→) and incoming (←) links.
Tapping a manager row opens an **action dialog**, not a direct jump. Its title
shows `source → target`; **Open '<target>'** opens the resolved target's sheet
(also for an incoming row, whose target is the current object).

**Invert** swaps the endpoints for any type combination but keeps the **exact
relationship label**: `A → B (Father)` becomes `B → A (Father)`, not “Son”.
An existing reverse edge with the same label is reused instead of duplicated.
Unresolved targets cannot be opened/inverted. Deleting an object removes links
resolved to it, not unrelated namesakes or unresolved legacy links.

## Shared series

Use **Tools → Character Tracker → Link to series** to pick an existing series or
create one. The current source is saved first; the destination is validated and
merged in a detached snapshot, then saved before book settings switch.
Same-type matches combine notes, aliases, metadata and relationships; other types
remain distinct. Ambiguous identities abort the operation.

While linked, the same menu offers **Switch series** and **Unlink from series**.
Switching is not renaming: it merges the current shared objects into the selected
destination. Unlinking preserves the shared series and restores the book's
previous independent object list (empty if it never had one); it does **not** copy
the shared list into the book. A failed transition keeps the original active
database/settings and pending dirty edits, and reports an error.

**Delete a series…** is available in the series picker. After confirmation it
removes the shared file and backup; other linked books lose access to that data.
Deleting the current series first prepares the per-book destination and cancels
pending saves. Filesystem failures are reported, not announced as success.

## Storage, recovery and backups

- **Per book:** `characters.json` in KOReader's supported custom sidecar location,
  commonly the book's `.sdr` directory. Missing directories are created on save.
  KOReader's configured/central sidecar candidates support books whose directories
  are not writable; the exact path depends on KOReader settings/platform.
  Only a genuinely new database may fall back to another missing candidate after
  a write failure. An existing damaged/inaccessible database is never silently
  bypassed to create an editable shadow copy.
- **Legacy reads:** supported custom sidecars and older sidecar locations are
  checked before the legacy adjacent `<book_path>.characters.json`. The first
  existing/recoverable database is used; an unreadable/corrupt candidate is not
  silently skipped in favour of another location. Existing legacy files remain
  at their selected path; this is not an automatic move to a new directory.
- **Series:** `<KOReader data directory>/character_tracker/<encoded-name>.json`.
  New names use reversible encoding: spaces become `_`, literal underscores
  `%5F`, and other bytes except letters/digits/hyphens are percent-encoded.
  For example, `A B` and `A_B` remain distinct. Old filenames are used only when
  explicitly selected from discovered files (and that exact path is remembered),
  never guessed from a newly entered name. Lossy old filenames cannot reveal
  their original punctuation reliably.
- Files remain plain, unversioned **JSON arrays**. Legacy fields are validated
  and normalized. IDs generated during normalization never reuse existing object
  or relationship-target IDs. All owners of a duplicated ID receive new IDs:
  links to the old duplicated ID remain unresolved, retaining their legacy
  text/metadata rather than choosing
  an arbitrary owner. Uniquely resolved old name-based links migrate to IDs;
  ambiguous/dangling links are retained. Invalid entries block loading rather than
  being silently discarded.
- Rename, alias edits/deletion, object deletion and Nature pin originally unique
  legacy links before changing name/type lookup. If the operation would change
  the candidates of an unresolved link, it is visibly refused without deleting
  that link or partially changing the graph. Resolve such links explicitly first.
- IDs belong to one book/series dataset. Switching datasets (including unlink or
  book reload) closes object sheets and their managers/pickers instead of attaching
  them to another object with a coincidentally identical ID. General lists refresh.
  Same-dataset import/fusion still refreshes surviving objects through stable IDs.

Saves return success/error, check JSON encoding, directory creation, file writes,
close, verification and rename. A same-directory temporary file is renamed into
place and an existing validated primary is retained as `<path>.bak`. There is
**no truncate/delete-original fallback** if replacement fails. A failed save keeps
edits dirty in memory and shows a storage error; it is not a successful save.
Keep the book/session open, correct permissions/free space and retry saving before
reopening or exiting: unsaved memory is not crash recovery.

An invalid/unreadable primary can recover from a **validated** `.bak`, with a
visible warning and a scheduled repair. The valid backup is not replaced by the
corrupt primary. If neither copy is usable, editing/saving is blocked and a
visible error asks you to restore a valid database and reopen the book. A truly
missing primary **and** backup starts an empty database.

The backup is a last-good snapshot, not version history. Copy databases, their
backups and relevant KOReader book settings before manual changes. Edit JSON only
with the book closed. Checked rename-based replacement is not a guarantee against
power loss, filesystem corruption or all removable-media behavior; there is no
fsync/power-cut durability claim. Test on your actual device and keep external
backups.

## Development and verification

See [tests/README.md](tests/README.md) for native Lua 5.1/LuaJIT commands, the optional
Lupa bridge, the twelve-issue regression map and the physical-device checklist.
CI runs the same Lua runner on both native runtimes. Stubbed tests do not prove
native rendering, e-ink repainting or physical-device compatibility.

Production modules: `_meta.lua` (metadata), `main.lua` (KOReader integration/UI),
`model.lua` (validation/identity/graph operations), `storage.lua` (checked I/O).

## License

GNU **GPL-3.0**, as supplied in [LICENSE](LICENSE). This project is not AGPL;
the authoritative license file is unchanged.
