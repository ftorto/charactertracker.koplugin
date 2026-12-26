# Character Tracker — KOReader Plugin

Track characters, locations, factions, items, aliases, notes and directed
relationships while reading, per book or across a series. Uses native KOReader
menus and sheets.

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
- Alternatively, use **Tools → Character Tracker → Add character**, **Add location**,
  **Add faction** or **Add item** to enter a name and optional note. The default
  type is `character`; the other commands explicitly choose another type.
- **Object list** opens four text tabs: **Characters**, **Locations**, **Factions**
  and **Items**, with Characters selected each time the list opens. Each tab keeps
  the usual sorting; empty tabs remain accessible. Tap an object for its sheet.
  Names and aliases use KOReader's Unicode-aware lowercase comparison. Different
  types can share a name; ambiguous same-type matches are not silently merged.

Selected text is used as a name only: the plugin does **not** create a persistent
highlight/position anchor, link notes to a passage, index the whole book, or
provide jump-to-passage navigation.

## EPUB object links (3.1.0)

Enable **Tools → Character Tracker → Display settings → EPUB object links**
to underline visible names and aliases of characters, locations, factions and items.
This per-book option is **off by default**, alongside the existing field display
settings. Tap an underlined name to open its sheet; if several objects share it,
a typed chooser offers only those candidates. The longest overlapping name wins,
and later occurrences remain linked. Comparison uses KOReader's Unicode casefold
with combining accents and normalized whitespace, without partial-word matches.

This is a temporary ReaderView overlay for reflowable **EPUB** documents, not
an EPUB edit, annotation or persistent link. Existing hyperlinks and selection
take priority; unmatched taps, long presses and navigation retain their normal
behavior. Names split across inline markup can match, but visible paragraph,
CSS block and line-break boundaries are not joined. Names must be fully present
in the displayed view. Unsupported APIs and failed extraction leave it unlinked
rather than guessing.

Work starts after the initial page paint, in cancellable slices. The name index
is kept in memory, node text is read once per scan, and up to eight views are
cached. Page/position changes, reflow, database edits or switching datasets discard
stale results; disabling or closing cancels scheduled work. No extraction runs
while ReaderView reports active scrolling. Underlines may appear after a short
delay; indexing a large database can take longer.

Safety limits skip a view rather than publishing incomplete results: at most
12,000 traversal positions, 64 KiB per text node, 20,000 indexed names/aliases,
and 512 UTF-8 bytes per normalized name. Extremely large or unusual documents
may therefore have no links. The slice target is 2 ms of Lua CPU work, not a
hard deadline on native calls or allocations. Navigation cost is not guaranteed
to be zero. Desktop CRengine compatibility and regression tests are described in
[tests/README.md](tests/README.md); physical-device rendering, gestures and
performance remain unverified.

## Object sheets

Manage aliases, notes, a 0–5 rating (0 = unrated), role, rename and deletion.
Per-book **Display settings** hide fields without removing their data.
Open lists and sheets refresh after changes; removed-object sheets close.

- **Nature** changes the type in **one tap**, cycling
  `character → location → faction → item → character`. IDs, names, notes, roles,
  ratings and existing relationships are retained; changing type does not merge
  namesakes.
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

Create predefined or custom directed links between any two different characters,
locations, factions or items. Choose the target, then a relationship type. The available
presets depend on both endpoint types; **Custom…** accepts a literal label for
every pair. French preset labels are available when KOReader is set to French.
The manager and sheet distinguish outgoing (→) and incoming (←) links.

| Source → target | Predefined labels |
| --- | --- |
| Character → character | family, parent of, child of, ancestor of, descendant of, sibling of, lover of, boss of, works for, mentor of, student of, ally, enemy, friend |
| Character → faction | member of, ally, enemy |
| Faction → character | has member, ally, enemy |
| Character → location | from, lives in |
| Location → character | origin of, home to |
| Faction → faction | ally, enemy, part of, contains |
| Faction → location | based in |
| Location → faction | base of |
| Location → location | part of, contains |
| Item → character | owned by, used by, given by, wanted by, associated with |
| Character → item | owns, uses, gave, seeks, associated with |
| Item → location | stored in, found in, from |
| Location → item | stores, found at, origin of |
| Item → faction | owned by, used by |
| Faction → item | owns, uses |
| Item → item | part of, contains, paired with |

An incoming predefined link shows the reciprocal: for example, `A → B (parent
of)` appears as `B ← A (child of)` from B. **Invert** swaps endpoints and stores
that reciprocal; it does not create a second edge just to show an incoming link.
The reciprocal pairs are parent/child, ancestor/descendant, boss/works for,
mentor/student, member/has member, from/origin, lives in/home to, part of/contains,
based in/base of, owned by/owns, used by/uses, given by/gave, wanted by/seeks,
stored in/stores, found in/found at, and paired with/paired with. Family, sibling,
lover, ally, enemy, friend and associated with are symmetric. A custom label stays exactly the same in both directions. An existing
reverse edge of the same kind and reciprocal type is reused, preserving metadata.
Tapping a manager row opens an **action dialog**, not a direct jump. Its title
shows `source → target`; **Open '<target>'** opens the resolved target's sheet
(also for an incoming row, whose target is the current object).

Unresolved targets cannot be opened/inverted; their type editor offers custom
labels rather than guessing the target type. Deleting an object removes links
resolved to it, not unrelated namesakes or unresolved legacy links.

### Legacy relationship migration

Back up existing databases before upgrading. When a dataset is loaded, imported
or opened for a series transition, these old keys are converted:

- Resolved character → character: `father`/`mother` → `parent of`;
  `son`/`daughter` → `child of`; `brother`/`sister` → `sibling of`;
  `spouse`/`lover` → `lover of`; `servant` → `works for`; `master` → `boss of`;
  `mentor` → `mentor of`.
- Character → location: `from_location` → `from`; character → faction:
  `belongs_to_faction` → `member of`. Location → location `inside_location`
  and faction → faction `inside_faction` become `part of`.
- `located` → `part of` for all endpoint types, including unresolved targets.
  `present_in` stays unchanged as a custom label. Existing `family`, `friend`,
  `ally` and `enemy` are presets only for applicable endpoint pairs.

Other unmatched or ambiguous legacy values remain custom and unresolved targets
are never guessed. The old format did not record whether a label was predefined
or custom: an old custom label identical to a legacy preset can therefore be
converted as a preset. Newly entered custom labels are marked and remain literal
even when their text matches a preset. The marker uses an available reserved
`_charactertracker_relation_v1` field (or a numbered variant) without overwriting
other metadata. An old user field already containing the exact reserved marker
value cannot be distinguished from a previously processed marker.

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

Production modules: `_meta.lua` (metadata), `main.lua` (KOReader lifecycle,
dataset management and persistence), `ui_components.lua` (reusable menus),
`object_list.lua` (shared alias-aware list and picker) and `object_detail.lua`
(object view), `actions_*.lua`
(object, note, alias, relationship, rating and merge actions), `series_ui.lua`
(series dialogs), `model.lua` (validation/identity/graph operations), and
`storage.lua` (checked I/O).

## License

GNU **GPL-3.0**, as supplied in [LICENSE](LICENSE). This project is not AGPL;
the authoritative license file is unchanged.
