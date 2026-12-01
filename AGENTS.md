# Repository guide

- This is a KOReader plugin targeting **Lua 5.1 and LuaJIT**. Install only `charactertracker.koplugin/`; KOReader supplies production dependencies. Do not add test dependencies to the plugin.
- `charactertracker.koplugin/main.lua` integrates KOReader UI, dataset lifecycle and scheduled saves; `model.lua` is pure Lua validation/identity/graph logic; `storage.lua` handles checked JSON persistence. `_meta.lua` supplies plugin metadata.
- Databases are unversioned JSON arrays. Preserve unresolved/ambiguous legacy relationships and dataset-local IDs; never silently choose an ambiguous match. Open object-bound views must not survive a dataset switch and bind to another dataset's coincidentally identical ID.
- Storage failures must retain dirty edits and report errors. Preserve validated backups and checked temporary-file replacement; never truncate/delete the only good copy as a fallback. See `README.md` for recovery and series-transition invariants.

## Verification

Run from the repository root; the parent directory is required by real filesystem tests:

```sh
mkdir -p /tmp/opencode
lua5.1 tests/run.lua
lua5.1 tests/check_modules.lua charactertracker.koplugin/*.lua
luajit tests/run.lua
luajit tests/check_modules.lua charactertracker.koplugin/*.lua
git diff --check
```

For a focused suite, append `model`, `storage`, `series`, `actions` or `ui` to `tests/run.lua`, e.g. `luajit tests/run.lua ui`. CI uses both native runtimes; when unavailable, `tests/README.md` provides a `uv`/Lupa bridge for both engines and module checks.

Tests execute production modules with KOReader widget/scheduler/Unicode stubs and a test-only JSON codec. Filesystem tests retain isolated fixtures under `/tmp/opencode/charactertracker-storage-*`. These tests do not verify native rendering, full Unicode behavior or device/filesystem compatibility; use the disposable-data physical-device checklist in `tests/README.md` when relevant.
