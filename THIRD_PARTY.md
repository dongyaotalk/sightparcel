# Sources and dependency ledger

## Reference only

These snapshots are design references. No code or assets have been imported. They are neither build inputs nor submodules. The four commits carry matching MIT license text with the copyright lines for 2026 LouieTang and 2026 sniplite contributors.

| Repository and fixed commit | Files inspected or selected for study | Question for independent tests |
| --- | --- | --- |
| [MrTangLuyao/sniplite](https://github.com/MrTangLuyao/sniplite/tree/7f5091422ee90d7b1c79917d38185f585f0d0da8) · `7f5091422ee90d7b1c79917d38185f585f0d0da8` | `build.zig`, `src/platform/macos/macos_capture.m`, `macos_permissions.m`, `macos_pin_test.m` | Does revocation stop capture and release native resources? |
| [hpcex/sniplite_mod, Zig parent](https://github.com/hpcex/sniplite_mod/commit/f38ddfcd957da127a1d5516b2d7c303cc4cbbb81) · `f38ddfcd957da127a1d5516b2d7c303cc4cbbb81` | `src/capture/session.zig`, `src/annotation_test.zig` | Do double-click and cancellation have unambiguous outcomes? |
| [hpcex/sniplite_mod, Windows port](https://github.com/hpcex/sniplite_mod/commit/064302e487a0feacb2f7c3416a10c85feb9f1f06) · `064302e487a0feacb2f7c3416a10c85feb9f1f06` | `CMakeLists.txt`, `tests/core_tests.cpp` | Which checks belong in a platform-independent core? |
| [hpcex/sniplite_mod, C++20 snapshot](https://github.com/hpcex/sniplite_mod/tree/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee) · `64bf47cfba0622dbdeba69a55104c01ac7aeb5ee` | `src/platform/windows/win_capture.cpp`, `src/cpp/graphics/cpu.cpp`, `src/cpp/capture/stitcher.cpp` | Do pixel operations match a scalar reference and reject ambiguous overlaps? |

[Upstream license](https://github.com/MrTangLuyao/sniplite/blob/7f5091422ee90d7b1c79917d38185f585f0d0da8/LICENSE) · [Port license](https://github.com/hpcex/sniplite_mod/blob/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee/LICENSE). Upstream downloads, CI history, package size and performance do not establish any result for this project.

## Adopted or adapted

None. Before importing anything, record the source URL, revision, exact source and destination files, changes, author, license and required notices. Preserve applicable copyright and permission text. Check rights for each asset, font, SDK and model separately.

### T01 source verification

The four pinned Git blobs for `LICENSE` have identical SHA-256 `344e761064930e185d17e436ea7f0c5d14876d2c1c627fdadd78f08a7d7f2589`. In addition to the upstream and main links above, see the [Zig parent license](https://github.com/hpcex/sniplite_mod/blob/f38ddfcd957da127a1d5516b2d7c303cc4cbbb81/LICENSE) and [initial C++ port license](https://github.com/hpcex/sniplite_mod/blob/064302e487a0feacb2f7c3416a10c85feb9f1f06/LICENSE). The [baseline](docs/development/baseline.md) records the source differences, four build configurations and remote check evidence. No reference executable, script, model or example was run or embedded.

## Original work and tooling

The project-specific skeleton, tests, workflows and documentation are original SightParcel work. The lockfile contains only `sightparcel-core`. No third-party Cargo dependencies or Python packages are required at bootstrap. GitHub Actions and cargo-deny are verification tools, pinned in [CI](.github/workflows/ci.yml).

The [fixture generator and patterns](tests/fixtures/README.md), [trial summarizer](scripts/bench_capture.py) and regression tests are original MIT work. The tools use only Python's standard library, including its zlib interface. They add no packaged dependencies or production decoder. The generated files remain temporary.

For new dependencies review the actual locked graph, target and feature combinations, purpose, alternatives, build cost, binary size, provenance, SPDX expressions and notices. Review each AND obligation and the selected OR branch. [Policy](deny.toml) applies to unpublished members as well. Exceptions require a separate decision and governance review.
