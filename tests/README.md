# Regression testing

Run all commands from the **repository root**, not the installed plugin folder.
Only `charactertracker.koplugin/` is installed on a device. Everything under
`tests/` is test-only; there are no additional production dependencies.

## Native Lua 5.1 and LuaJIT (also used by CI)

On Debian/Ubuntu, install the two standalone interpreters if needed:

```sh
sudo apt-get update
sudo apt-get install --no-install-recommends lua5.1 luajit
```

Then run:

```sh
mkdir -p /tmp/opencode
lua5.1 -v
lua5.1 tests/run.lua
lua5.1 tests/check_modules.lua charactertracker.koplugin/*.lua
luajit -v
luajit tests/run.lua
luajit tests/check_modules.lua charactertracker.koplugin/*.lua
git diff --check
```

Expect **0 failed** per full suite, and **16 modules compiled and loaded** per
module check. A failed test or module load exits nonzero.
The module checker compiles and executes all supplied files with KOReader stubs;
the shell glob includes every current plugin Lua module, including `_meta.lua`.
This verifies syntax/load-time dependencies, not native KOReader rendering.

Select a suite by appending `model`, `storage`, `series`, `actions`, `ui` or `page_links`:

```sh
lua5.1 tests/run.lua storage
luajit tests/run.lua ui
```

`.github/workflows/tests.yml` defines separate native Lua 5.1/LuaJIT jobs on
Ubuntu 24.04 with the same commands, read-only repository permission and no
persisted checkout credentials. Its sole action is pinned to a full commit SHA.
Interpreter packages come from Ubuntu repositories (not immutable package locks).
The workflow definition is not evidence that a hosted run has already passed.

## Optional local bridge when native interpreters are unavailable

With `uv` installed, this self-contained command uses Lupa's embedded Lua 5.1 and
LuaJIT 2.1 engines. It needs no script from a controller session or `/tmp` bridge:

```sh
mkdir -p /tmp/opencode
uv run --no-project --with lupa==2.8 python - <<'PY'
import importlib
from pathlib import Path

for engine in ("lua51", "luajit21"):
    print("ENGINE", engine, flush=True)
    runtime = importlib.import_module("lupa." + engine).LuaRuntime()
    runtime.globals().arg = runtime.table_from([])
    runtime.execute('dofile("tests/run.lua"); io.stdout:flush()')
    # Fresh VM: module checking must not rely on suite-created global state.
    runtime = importlib.import_module("lupa." + engine).LuaRuntime()
    paths = sorted(str(path) for path in Path("charactertracker.koplugin").rglob("*.lua"))
    runtime.globals().arg = runtime.table_from(paths)
    runtime.execute('dofile("tests/check_modules.lua"); io.stdout:flush()')
PY
git diff --check
```

The first invocation may download the test-only Python/Lupa environment. Add
`--offline` to `uv run` when the required environment is already cached. Lupa is
not a plugin dependency, and embedded-engine results are not standalone-CLI or
device results. CI deliberately uses native interpreters, not Lupa.

## Isolation and limits

### EPUB overlay coverage and native evidence

`page_links_spec.lua` covers split text nodes and rendered block boundaries,
accents/casefold, word and viewport boundaries, repetitions, overlapping names,
all object types and ambiguous aliases. It also exercises cancellable scheduling,
bounded caching, scrolling/reflow invalidation, reused IDs after dataset changes,
actual ambiguity-picker filtering, painting, taps, link/selection priority,
unsupported formats/APIs, disabling and closing. `ui_spec.lua` verifies per-book
defaults/persistence and the ReaderUI lifecycle hooks.

On 2026-12-07, the production scanner was additionally run through an adapter
against the official KOReader v2026.07.1 desktop CRengine and real utf8proc.
Eight generated EPUB cases verified inline spans, CSS inline paragraphs, hidden
text and inline boxes versus separate paragraphs, CSS blocks, visible `br` and
identical blocks. A Unicode EPUB matched composed/decomposed Élo, Greek and
Cyrillic names. A long EPUB exercised opening, forward/back navigation, two
columns and scroll at position 1234: 22, 22, 22, 44 and 24 visible occurrences,
respectively. Observed scanner CPU totals were about 7–17 ms on this desktop,
with 31–62 slices (maximum observed slice below 1 ms). These are synthetic fixture
measurements, not navigation latency, physical-device results or guarantees.
The native adapter provided geometry and text traversal, not the full reader UI.
Three more fixtures verified that inline prefix/suffix letters prevent a partial
name match, while adjacent paragraphs are valid word boundaries.

Before relying on this on a device, use disposable book data and record the
KOReader version, device and results:

- Open an EPUB with the setting off, then enable it in Display settings; check
  persistence after closing/reopening and that other display options are unchanged.
- Add primary names and aliases for all four types, including an ambiguous alias,
  accents, repetitions and overlapping names; check underline alignment and chooser.
- Check inline fragments, paragraph/CSS blocks, `br`, hidden text and viewport edges.
- Navigate forward/back and jump rapidly; change font size, rotation, margins,
  two-column layout and scroll mode; verify no stale or offscreen underlines.
- Tap a linked name, an EPUB hyperlink and unlinked text; long-press/select text,
  open menus and use existing highlights; confirm normal gesture priority.
- Rename/delete/edit aliases and switch datasets that reuse IDs while work is
  pending or a chooser is open; old objects must never open in the replacement base.
- Disable, suspend and close during scanning; verify no delayed repaint or callbacks.
- Compare page-opening and page-turn timing with the option off/on, cold/warm cache
  and a large database. Check delayed underline appearance separately from page
  navigation; report observations, not a claim of zero impact.

The runner loads real plugin Lua modules. `support.lua` stubs only KOReader
dependencies, widgets, scheduler and Unicode adapter. `json_fixture.lua` is a
test-only JSON codec. The Unicode stub covers selected composed/decomposed
accented, Greek and Cyrillic fixtures, not the complete Unicode implementation.

Filesystem tests create uniquely named directories under
`/tmp/opencode/charactertracker-storage-*` and deliberately retain them for
inspection. The parent must exist (hence `mkdir -p` above). They never use actual
books, sidecars or user settings. Other filesystem tests use in-memory adapters
with deterministic permission/read/write/close/short-write/rename/delete faults.
No device storage fault should be simulated against real reading data.

## Coverage map: all twelve original audit findings

Test names below are searchable in the indicated files; these are assertions
against corrected behavior, not tests expecting the original bugs.

| Audit | Automated coverage and additional evidence |
| --- | --- |
| 1. Existing-name series merge loses graph/metadata | `series_spec.lua`: `import merges existing-object relationships, metadata and aliases without touching snapshots`, `import remaps colliding IDs for every source edge and never matches another type`; identity/orphan/legacy-edge collision cases. |
| 2. Unchecked close/destructive save fallback/no result | `storage_spec.lua`: `storage checks every I/O stage without truncating primary or deleting good copies`, failed primary/backup replacements, invalid encoding/validation, real JSON round-trip; `main failed save retains dirty state, warns, and does not sort the active collection`. |
| 3. Link/unlink switch after failed source/destination save | `series_spec.lua`: `link source save failure preserves active graph, settings, dirty state and invalidates queued save`, target validation/write failure, successful write-before-commit, unlink source/destination failures. |
| 4. Corrupt/unreadable/root/entry JSON becomes editable empty data | `model_spec.lua`: malformed roots/collections/entries; `storage_spec.lua`: missing vs malformed, permission/read/close errors, protected corrupt load and all edit/delete callbacks, validated/orphan/truncated-file backup recovery. |
| 5. Legacy filename guessing and non-reversible names | `series_spec.lua`: `new series names never guess lossy legacy paths and spaces differ from underscores`, explicitly selected legacy filename across reopen, discovery round-trip and picker path handoff. |
| 6. Cross-type/ambiguous identity and Unicode case | `model_spec.lua`: typed lookup, ambiguous aliases, Unicode names/aliases/whitespace, primary-name alias rejection and authoritative IDs; `ui_spec.lua`: ambiguous highlight/typed-add chooser; `series_spec.lua`: ambiguous import rejected. |
| 7. Stale open lists/callbacks, sorting at save | `ui_spec.lua`: rating/rename/deletion refresh, merge/import/series graph replacement, stale object/edge/note/alias callbacks, display toggles, merge-picker lifecycle, native close cleanup; `storage_spec.lua`: save does not reorder active collection. |
| 8. Missing sidecar/read-only storage | `storage_spec.lua`: `main sidecar selection creates directories and falls back only for a new database`, legacy reads/corrupt fallback refusal, existing database failure cannot silently switch sidecar, series path candidate isolation. Real platform placement remains a device check. |
| 9. Unchecked series deletion/queued saves/mislabeled rename | `series_spec.lua`: deletion source/destination/backup/primary/recovery failures, active deletion validation and queued-save invalidation, same-display-name path identity, `series options accurately label switching rather than renaming`. |
| 10. Legacy rating/collection normalization and own-name aliases | `model_spec.lua`: legacy metadata preservation, ratings including nonfinite inputs, malformed collections, own primary/alias collisions and valid alias editing. |
| 11. No tests/CI, monolithic untestable logic | Five suites exercise production model/storage and UI/action modules; native dual-runtime CI; all-module compile/load checker. No broad framework rewrite or runtime test dependencies. |
| 12. Incorrect README/checklist/highlight/storage/navigation/license | `ui_spec.lua`: immediate highlight/default character/no anchor, known alias, ambiguity chooser, explicit relationship target action; storage/series tests above anchor path claims. README, metadata and checklist reviewed against code and unchanged GPL-3.0 `LICENSE`; prose/license accuracy requires review, not only unit tests. |

## Coverage map: new requirements and cross-cutting guarantees

| Requirement | Tests |
| --- | --- |
| New objects default to character | `UI highlight immediately creates a default character without storing an anchor`; model/add-character paths, explicit location/faction/item cases. |
| One Nature tap cycles all types and preserves fields/links | `actions_spec.lua`: `nature cycles all types preserving identity metadata and relationships`, incoming legacy-identity/capture/ambiguity cases, failed save; `ui_spec.lua`: `UI Nature cycles in one tap and refreshes despite failed save`. |
| Invert swaps endpoints and uses reciprocals for presets or literal custom labels | `actions_spec.lua`: inverse-preset deduplication and custom twins, metadata retention, stale/missing/ambiguous/self rejection and save failures; `ui_spec.lua`: pair-specific choices, incoming/outgoing labels, French labels and custom round trips. |
| Merge picker same-type/sorted/confirmed; list and pickers share alias-aware rows | `ui_spec.lua`: Merge picker filtering/sorting/confirmation, confirmation type recheck, and `UI global, merge and relationship lists share alias rows and dispatch actions`; `actions_spec.lua`: fusion rejects cross-type/missing/identical/duplicate IDs, every same-type pair. |
| Survivor ID/name/type; absorbed aliases, notes, max rating/role conflicts | `actions_spec.lua`: `fusion preserves survivor identity and combines aliases notes and conflicting metadata`, empty roles/all types, duplicate own aliases/notes, duplicate edge metadata. |
| Redirect incoming/outgoing ID and legacy links; no silent graph loss | `actions_spec.lua`: cyclic/legacy/typed links, created vs pre-existing self-links, original-snapshot identity and ambiguous rejection; `series_spec.lua`: ID remap, orphan reservation and capture prevention. |
| Dirty errors, no only-copy deletion, legacy arrays/IDs still readable | Storage/series fault tests, real backup repair, protected callback tests, model normalization/ID migration and `all object actions propagate save errors retain dirty edits and suppress success callbacks`. |
| Native Lua/API compatibility, no device overclaim | Dual-runtime runner and all-module load checks; native upstream widget API sources are recorded in the Task 5 report. Actual device/UI behavior remains unchecked below. |

## Final-review identity regressions

- **I1, normalization boundary:** `storage_spec.lua` tests `storage load migration
  save never captures an orphan ID for a legacy object` and `storage load migration
  save never chooses the first duplicate ID owner` use actual isolated JSON files,
  `Storage.read`, `loadData`/migration and save/reload. Both duplicate input orders
  must leave the old target ID unresolved with legacy text/metadata intact.
- **I2, identity edits:** `ui_spec.lua` parameterizes `UI identity preflight prevents
  unresolved capture on ...` across rename, object deletion, alias add/edit/delete,
  and `UI identity preflight pins originally unique edges on ...` across name/alias
  edits. Assertions check actual resolution and incoming edges, not just counts.
  `storage_spec.lua` adds `identity mutation refusal and unique edge pinning survive
  checked storage round trips`, including atomic rejection and no later rebinding.
- **I3, dataset-local view IDs:** `UI dataset transition closes all object views
  for ...` covers colliding IDs, same-name/different-ID merging and unlink. It
  checks sheets, all three managers, merge/link/object-choice pickers, refreshed
  general lists and stale Nature callbacks. Book reload has its own collision test.
  Existing same-graph import/fusion tests retain live stable-ID refresh coverage.
- **M1, optional bridge logs:** the documented bridge explicitly flushes Lua stdout
  after each suite/module run, before Python announces the next engine.

## Physical-device checklist

**Not performed by this delivery.** Use disposable books and fixture databases,
not your reading library. Record KOReader version, device, filesystem, sidecar
setting and results. Back up fixture primaries, backups and book settings first.

- [ ] Install only the plugin folder; open a fixture book; restart and verify
  object persistence. Exercise character/location/faction/item creation, optional
  notes, aliases, ratings, roles, renames and all display toggles.
- [ ] Select an unknown name: immediate character sheet, no confirmation or
  passage anchor. Try a unique alias and same-name multi-type ambiguity chooser.
- [ ] Test accented/Greek/Cyrillic and long names, narrow screens and translated
  labels. Check keyboard, touch selection, scrolling, focus, back/close controls,
  refresh scroll position and e-ink repainting/ghosting.
- [ ] Keep list/sheet/managers open while renaming/rating/changing Nature. Check
  the one-tap four-type cycle, sorting and live labels, then delete an object
  and verify no stale row reopens it. Reopen/close managers repeatedly.
- [ ] Invert outgoing and incoming, same-/cross-type and custom-label links.
  Check label unchanged, reverse deduplication and explicit Open target action.
- [ ] Merge same-type fixtures with aliases, different notes, ratings, conflicting
  roles/metadata, incoming/outgoing/legacy/unresolved links; confirm survivor
  ID/name/type and all retained information after reopening. Other types must
  not be offered; cancel confirmation once before merging.
- [ ] Link/switch/unlink fixture series, checking prior-book restoration rather
  than copying shared data. Try `A B`, `A_B`, `Saga!` and explicitly selected old
  filenames. Delete an inactive and then active fixture series; verify pending
  saves do not recreate it and other linked fixture books behave as documented.
- [ ] Verify configured central sidecars with a read-only fixture book directory,
  missing-sidecar creation and legacy adjacent-file reopening. Check actual
  paths; ensure an existing inaccessible/corrupt database is not bypassed.
- [ ] With the book closed, corrupt a fixture primary while keeping a good `.bak`;
  reopen and check visible recovery/repair. Then test two invalid copies: visible
  error and blocked edits, no overwritten file. Restore fixtures before continuing.
- [ ] On disposable storage only, provoke a reversible save permission/full-media
  error. Confirm a visible error, dirty in-memory edits and preserved good files;
  restore writable storage and verify an explicit later save persists changes.
  No success should be reported for a failed transition or deletion.

No emulator/physical-device run, power-cut experiment, RAM/latency benchmark or
filesystem durability certification is claimed by the automated suite.
