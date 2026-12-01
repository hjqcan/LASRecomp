# Contributing to ReAwakening

Thanks for wanting to help! Bug reports, randomizer logic fixes, testing on different hardware and code
contributions are all welcome.

> [!NOTE]
> This project is developed mostly with AI (see the README). Contributions written by hand, with AI assistance or
> anything in between are equally welcome - what matters is that a change works, is tested, and follows the rules
> below.

If you work with a coding agent, point it at [AGENTS.md](AGENTS.md) too.

## The one hard rule: no Nintendo files

Nothing owned by Nintendo may ever be committed or attached to an issue or pull request:

- no copies of the game in any form
- no extracted game files (`extracted/`), no generated code (`generated/`), no fonts (`.bfttf` / Switch `.ttf`)
- no game assets of any kind: textures, models, music, text, level files - also not "just one file for testing"
- no randomizer seed folders (`rando/`) - they hold data built from the game's files (older ones: modified game
  files); share the **seed ID** instead

Pull requests that include Nintendo files can't be merged. Screenshots and short clips of the game in bug reports are fine.

## Reporting bugs

Report bugs as a [GitHub issue](https://github.com/peiikai/LASRecomp/issues). Please include:

- your platform (macOS / Windows / Linux / Android / iPhone / iPad), hardware (CPU, GPU) and window size / aspect ratio
- what you did, what happened, and what you expected
- for randomizer problems: the **seed ID** (Randomizer, the seed's Copy seed ID), the settings, and where you got stuck
  (area / room, which items you had). A seed ID reproduces the exact seed on the same ReAwakening version.
- a screenshot or short clip if it's visual
- the log: `lasrecomp.log` in the data folder (see "Where files live" in the README), always the latest run - or if
  the problem was in an earlier run, that run's `lasrecomp-backup-*.log` (by date modified)

## Branches and versions

`main` holds the last release and isn't where development happens, so don't base your work on it.

- `develop`: where new work lands, for the next version. Base your branch on it and open your pull request against it.
- `release/<major>.<minor>` (for example `release/0.6`): fixes for a released version only. Base a fix on it when it
  should ship in the next hotfix of that version; maintainers carry it forward into `develop`.

Name your branch `type/short-name`, with the issue number when there is one:

- `fix/784-swamp-rock` for a bug fix
- `feature/weather-hazards` for something new
- `docs/...`, `ci/...` or `chore/...` for documentation, CI and housekeeping

Releases are tagged with [semantic versions](https://semver.org): `v0.6.0` is Beta 6 and `v0.6.1` its first hotfix
(the start screen shows them as Beta 6 and Beta 6.1). `v1.0.0` will be the first full release.

Before you start, and again before opening the pull request, compare your change with what's already on your base
branch: it moves quickly, and the fix or feature you have in mind may already be there or in progress. Rebase onto it
if it has moved since you branched.

## Building

See the README's "Building from source" for macOS, [docs/BUILD-windows.md](docs/BUILD-windows.md) for Windows,
[docs/linux.md](docs/linux.md) for Linux and [docs/android.md](docs/android.md) for Android.
In short: put your own game files (v1.0.0, v1.0.1 or v1.1.0) in `extracted/` (`exefs/` and `romfs/`), `make -j10`, `make gen`
once to recompile the game code from them, then `make -j10` again. The generator (`runtime/gen/`) is C++ and builds
with the app; no Python is needed for it.

## More documentation

- [docs/architecture.md](docs/architecture.md): how the parts fit together, from the game files to the renderer
- [docs/debug-hooks.md](docs/debug-hooks.md): the `LARECOMP_*` environment variables for testing and debugging
- [docs/vulkan-gpu-defaults.md](docs/vulkan-gpu-defaults.md): Vulkan settings that differ per GPU, and their switches
- [docs/save-format.md](docs/save-format.md): the save file layout and checksums

## Project layout

- `runtime/gen/` - the recompiler: translates the game's executables into C (`generated/`, never committed). The app
  runs it during setup; `make lasgen` builds it as a command-line tool (`make gen`). `runtime/gen/patches.cpp` holds
  code patches applied during generation; every patch site checks the original instruction word, so a wrong address
  fails loudly instead of silently. `runtime/gen/chunk_bounds.inc` holds where the C is split into files (made with
  `lasgen --new-chunk-bounds`; new cuts make every file compile once).
- `tools/gen.py` and its modules - the Python generator the C++ one was ported from, kept as the reference until the
  port has shipped. A change to the generator, a patch or the chunk cuts goes into both, and
  `tools/test_gen_cpp.py build/lasgen <game folder>` must report the C identical (gen.py needs a Python with
  unicorn, capstone and lz4, e.g. `python3 -m venv tools/venv && tools/venv/bin/pip install unicorn capstone lz4`).
- `runtime/game_addresses/` - the game's addresses, one table per game version: `versions.h` lists the versions
  by the main program's build ID (1.0.1 and 1.1.0 share one), `patches_<version>.h` holds the addresses used by the
  patch generator (read by `tools/game_addresses.py`, part of the game-library identity) and `runtime_<version>.h`
  the runtime-only ones (adding one does not invalidate generated code). Every version has the same names. The
  generator and the runtime pick the table by build ID (unknown IDs are refused); runtime code reads an address as
  `GA(NAME)`. Add a name to `*_v1_0_0.h`, then regenerate the others with `tools/version_map.py` (it maps code
  addresses through identical functions and refuses anything it can't map). Guest memory layout constants and
  object field offsets are separate. Instruction checks still guard patch sites.
- `runtime/` - the host side:
  - `kernel.c`, `loader.c`, `services/` - the Switch OS replacement
  - `hle/` - replacements and features (door jumps, keysanity, pots / bushes, souls, warps, input, ...)
  - `nvn/` - the graphics layer: command recording (`cmdbuf.c`), Metal (`renderer.m`, `metal.m`) and Vulkan
    (`vulkan/`) backends, the shader translator (`maxwell/translate.c`)
  - `ui/` - the ImGui overlay menu and the start screen
- `runtime/rando/` - the randomizer: seed generation (`solve/`), the game files a seed changes (`apply/`), the file
  formats (`fmt/`). See [docs/randomizer.md](docs/randomizer.md).
- `third_party/LAS-Randomizer` - the licence of LAS-Randomizer (MIT), whose randomizer `runtime/rando/` is ported from.
- `licenses/` - the license text of each third-party component the release packages carry, made by
  `tools/notices.py`, which also writes `THIRD-PARTY-NOTICES.txt` (shipped at the root of every package). When you add
  a bundled library or change a pinned version, update its entry in `tools/notices.py`, then run
  `python3 tools/notices.py fetch <id>` and `python3 tools/notices.py build`.

## Testing your change

- Build cleanly on your platform (`make -j10`). If you touch shared rendering code, say which backend you tested -
  a Metal change usually needs a Vulkan counterpart and the other way round.
- Test in game, and look at the result: a fix isn't verified until you've seen it work.
- Scripted test runs: `tools/shot.sh <frame> [seconds]` runs the game with `LARECOMP_*` environment hooks (scripted
  input, warps, seeds, scratch saves via `tools/fresh_save.sh`) and saves a screenshot. Many debug hooks are
  documented where they're defined - grep for `getenv("LARECOMP_`. Test runs use a scratch copy of the settings
  file; give them a scratch save folder too (`LARECOMP_SAVE_DIR`) so your own saves stay untouched.
- Randomizer changes: generate several seeds with different settings and check they complete (every location
  reachable). For dungeon room shuffle, `tools/doorjump_test.sh <seed>` walks every mismatched doorway and
  `tools/stairs_test.sh <seed>` every stairs and ladder.
- State that belongs to a seed must be reset when the player switches seeds in place: use an `RT_ON_RESET` hook
  (see `runtime/hle.h`).
- For an automated Vulkan validation run, set `LARECOMP_VK_VALIDATION_STOP=1`. This requires the Khronos validation
  layer and its debug callback, and exits with a failure status on the first validation error. Warnings continue.
  `LARECOMP_VK_VALIDATION=1` keeps the existing best-effort, log-only behavior.

For address-table changes, run `python tools/test_game_addresses.py`. It checks native/Python agreement,
patch-output fingerprints from the pre-refactor `beta_5` build, hook records, that every version has the same names
and uncentralized addresses without game files. With `--game v1_0_0=<folder> --game v1_0_1=<folder>` (your extracted
game files) it also checks every patch and hook instruction and the randomizer's patch sites on each version, and
that the committed tables match `tools/version_map.py`'s output. For full generation equivalence, generate from the same player-provided `exefs/main` and `exefs/sdk`
with both revisions, then run `python tools/test_game_addresses.py --compare-generated /path/to/before /path/to/after`.
The comparison checks every generated C file byte-for-byte.

## Tests

New menu text is written in English. Run `python3 tools/menu_strings.py check` to see what each language is missing;
untranslated text shows in English.

The app is called ReAwakening. CI fails a pull request that adds `LAS Recomp` to text players read (menus, messages,
the README and docs). Run `python3 tools/check_old_name.py` to check before you push. Folder names, `LAS Recomp.app`
and log lines keep the old name; the full list is at the top of that file.

`python3 tools/notices.py check` checks that `licenses/` and `THIRD-PARTY-NOTICES.txt` match the component list;
`python3 tools/notices.py package <file>` checks a built .zip, .tar.gz, .dmg, .AppImage, .apk or .laskit carries the
notices.

`python tools/test_save.py` exercises the production save handlers against temporary files, without game data.

`python tools/test_powerup_music.py` checks power-up music toggles, guest-state preservation and reboot resets without game data.

The randomizer's native random numbers: `tools/test_pyrandom.cpp` (build line at its top) checks
`runtime/rando/pyrandom.h` against values recorded from CPython's `random` (`tools/rando/pyrandom_golden.txt`), without
game data. Seed IDs must keep giving the same seeds, so a mismatch is a bug in the C++ side.
`tools/test_seed_record.c` (build line at its top) checks that seed records (`runtime/rando/seed.h`) answer every
setting the runtime reads as the older `settings.json` readers did, without game data. How seeds are made and applied,
`lasrando` and adding an option: [docs/randomizer.md](docs/randomizer.md).

`python tools/test_text_speed.py` checks the Text speed hooks (Normal, Fast, Instant) without game data.

The updater: `tools/test_update.cpp` (manifest, signature, the swap and its rollback; build line at its top) and
`tools/test_update_e2e.sh` (download, check, swap and restart against a local web server), without game data or network.

`python3 tools/test_spirv_varyings.py` checks the Vulkan backend's varying renumbering (on for Mesa drivers, for PanVK
before 26.1) on synthetic SPIR-V pairs: a vertex, tessellation evaluation or geometry shader with a fragment shader,
and the cases it must leave alone. It needs a C compiler and SPIRV-Tools.

`clang -O2 -pthread tools/test_soft_tracking.c -o build/test-soft-tracking && build/test-soft-tracking` checks the
Linux soft page write tracking (mprotect + fault handler) against writer threads and a querying thread. It needs 4K
pages: Linux, or macOS with `-arch x86_64` (Rosetta).

Build-cache regression tests use synthetic inputs and the production scheduler:
`python tools/test_build_cache.py` and `python tools/test_gamebuild_resume.py`.
On Windows, also run `python tools/test_windows_processes.py` to check independent
helper process trees, descendant cleanup and crash exit codes. `CC` / `CXX` select
the native compiler (defaults: `clang` / `clang++`). For a release smoke test,
cancel a real game-code build after some objects finish, resume it, inspect the
reused/compiled counts in the log, and launch the resulting game library.

## Code style

- Match the surrounding code: its naming, structure and comment density. Comments explain *why* (what the game does,
  what an address is, which seed or bug showed the problem), not what the next line does.
- Keep randomizer and game-facing text in the game's own style: pickup messages go through the game's message box,
  not custom pop-ups; settings get short labels, not paragraphs.
- New randomizer options must keep older seed IDs loading (see the seed ID notes in `runtime/ui/rando_tab.mm`).

## Pull requests

- Target `develop` (or `release/<major>.<minor>` for a hotfix; see "Branches and versions"), not `main`.
- Keep each pull request focused on one change; small is easier to review.
- Describe what changed, why, and how you tested it (platform, seeds, screenshots).
- Don't include personal paths or information in code, comments or commit messages.

## License

By contributing, you agree that your contributions are licensed under the project's [MIT License](LICENSE).
