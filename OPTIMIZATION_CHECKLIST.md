# Reliability and performance verification checklist

This is a behavior checklist, not a memory benchmark or device certification.
Automated evidence and the audit coverage map are in [tests/README.md](tests/README.md).

## Covered by executable regressions

- [x] Checked temporary-file writes, close/readback/rename checks and last-good
  `.bak`; no direct truncation or deletion fallback. Failed saves retain dirty
  state and report errors rather than successful persistence.
- [x] Invalid/unreadable databases block mutations; validated backup recovery
  warns and schedules repair without copying corrupt bytes over the good backup.
- [x] Sidecar creation and new-database fallback through KOReader candidates;
  existing bad files are not silently bypassed. Legacy adjacent files stay readable.
- [x] Transactional series link/unlink/switch: validate/write destination before
  switching active settings. Unlink restores the prior book list, not shared data.
- [x] Reversible new series filenames distinguish spaces/underscores/punctuation;
  legacy files are selected by discovered path, not guessed. Delete checks errors,
  handles backups and invalidates queued saves; switching is labeled accurately.
- [x] Typed Unicode-aware lookup, ambiguity handling, stable unique IDs and
  preservation of unresolved legacy edges; validated legacy collection/rating data.
  Normalization reserves orphan target IDs and reidentifies every duplicate owner
  without choosing one. Identity edits pin unique edges or visibly refuse changes
  to unresolved candidate sets, including rename/aliases/deletion.
- [x] Explicit same-type fusion retains survivor ID/name/type, absorbed names as
  aliases, distinct notes, highest rating and conflicting metadata in notes;
  series import also retains existing-object relationships and remaps source IDs.
- [x] One-tap Nature cycle and cross-type Invert retaining the exact label;
  reverse-edge deduplication and dirty-state/error propagation.
- [x] Open views refresh, sort before display and reacquire current objects by ID
  within the same dataset. Book/series transitions close object sheets, managers
  and object-bound pickers before a foreign dataset can reuse their local IDs.
  Stale callbacks cannot mutate removed/replaced objects or shifted rows.
  Native close-event cleanup unregisters refresh listeners.
- [x] Highlight creates a default character immediately, opens a unique known
  name/alias, or shows an ambiguity chooser. No persistent passage anchor is made.
- [x] Lua runner exercises real model/storage/main code with isolated KOReader
  dependencies, actual temporary files and injected I/O failures. CI defines
  native Lua 5.1 and LuaJIT jobs, with immutable action references.

## Implementation choices, not measured performance guarantees

- Normal mutations invalidate lazy name/relationship/list indexes; cached name
  keys are kept outside serialized object data. These are not zero-allocation or
  constant-time guarantees for all graph operations.
- Scheduled edits coalesce around a 3-second save delay; explicit object actions,
  series transitions and lifecycle events can force a save. Dirty state means
  “not yet persisted”, not durable storage or an automatic retry guarantee.
- Scrollable native `Menu` widgets and `TextViewer:reinit()` are used. Refresh
  lifecycle is tested with stubs and checked against upstream APIs, not profiled
  for RAM/CPU or certified for every KOReader release.
- Old name-based links are converted only when resolvable; IDs do not eliminate
  every graph scan. No automatic book-text indexing/underlining exists.

## Still to verify on physical hardware

- [ ] Execute the [device checklist](tests/README.md#physical-device-checklist)
  on the actual KOReader version/device, including small screens/localization,
  back/close controls, scrolling, keyboard behavior and e-ink repainting.
- [ ] Verify configured central sidecars on read-only book storage, actual
  filesystem replacement/error behavior and visible recovery dialogs using only
  disposable fixture books/data.
- [ ] Measure large-list/graph latency and memory before claiming improvements.
- [ ] Evaluate power-loss/removable-media durability separately. There is no
  fsync, power-cut, FAT replacement or “data can never be lost” guarantee.

No device/emulator execution or hosted CI run is implied by these checked items.
No license change, publication or automatic commit is part of this delivery.
