# Evidence baseline

Recorded 2026-12-29 UTC for [T01](https://github.com/dongyaotalk/sightparcel/issues/1). This record covers source inspection, repository checks and synthetic tools. It contains no measured desktop capture results.

## Bootstrap readback

- Root [8c56949c021cdce224fd8e78b63a2e255420b6b6](https://github.com/dongyaotalk/sightparcel/commit/8c56949c021cdce224fd8e78b63a2e255420b6b6) was the current origin/main and an ancestor of the task branch. The one-time initial commit has no PR.
- [Main push 52547219169](https://github.com/dongyaotalk/sightparcel/actions/runs/52547219169) succeeded on that SHA. The plan, core and [merge-check](https://github.com/dongyaotalk/sightparcel/actions/runs/52547219169/job/162580325271) succeeded. Contract was PR-only. There was no artifact package, FFI or host to exercise in P1.
- Before claiming the task, the GitHub API returned the [claimed label](https://github.com/dongyaotalk/sightparcel/labels/claimed), protected main and [active ruleset 30802572](https://github.com/dongyaotalk/sightparcel/rules/30802572) with no bypass actors. Main requires a PR, an up-to-date base and `merge-check` from GitHub Actions app 15368. The single-maintainer policy requires zero approvals. Squash is the sole merge method. Force pushes and deletion are blocked. Auto-merge is off and no merge queue rule applies.

## Fixed reference sources

The observed remote main heads matched both pinned snapshots. Keep these commits fixed even when their branches advance. See the [source and license ledger](../../THIRD_PARTY.md) for full attribution.

| Snapshot | Evidence at the pinned revision | Limits |
| --- | --- | --- |
| Upstream [7f5091422ee90d7b1c79917d38185f585f0d0da8](https://github.com/MrTangLuyao/sniplite/tree/7f5091422ee90d7b1c79917d38185f585f0d0da8) | [build.zig](https://github.com/MrTangLuyao/sniplite/blob/7f5091422ee90d7b1c79917d38185f585f0d0da8/build.zig) selects Windows C or Mac Objective-C alongside Zig. The Mac path selects x86_64 or arm64 and invokes clang via xcrun. | The [Mac subtree](https://github.com/MrTangLuyao/sniplite/tree/7f5091422ee90d7b1c79917d38185f585f0d0da8/src/platform/macos) has 16 files including capture, consent, composition and pin tests. Presence alone proves no build or live capture. |
| Mod [f38ddfcd957da127a1d5516b2d7c303cc4cbbb81](https://github.com/hpcex/sniplite_mod/commit/f38ddfcd957da127a1d5516b2d7c303cc4cbbb81) | Direct child of the upstream snapshot. Changes include double-click selection and annotation tests. Its Zig build file matches upstream byte for byte. | The [Mac subtree](https://github.com/hpcex/sniplite_mod/tree/f38ddfcd957da127a1d5516b2d7c303cc4cbbb81/src/platform/macos) also has 16 files. This is the parent immediately before the port. |
| Port [064302e487a0feacb2f7c3416a10c85feb9f1f06](https://github.com/hpcex/sniplite_mod/commit/064302e487a0feacb2f7c3416a10c85feb9f1f06) | Switch to C++20, MSVC, CMake and Ninja for Windows. | No files remain under `src/platform/macos`. The exact-SHA Actions query returned zero runs. |
| Mod main [64bf47cfba0622dbdeba69a55104c01ac7aeb5ee](https://github.com/hpcex/sniplite_mod/tree/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee) | The later [CMake file](https://github.com/hpcex/sniplite_mod/blob/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee/CMakeLists.txt) selects the C++ label source and static CRT, static core and Win32 executable. [build.bat](https://github.com/hpcex/sniplite_mod/blob/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee/build.bat) selects x64, Release, CTest and a dist copy. | No Mac subtree or tracked workflows. CTest declares `sniplite_tests`, `recall_test` and `win_hdr_test`. All remain unverified. |

### Windows C++ build declarations

The four `SNIP_EDITION` selections below describe CMake switches. The default batch invocation selects one configuration. No builds, tests, binaries or device timings were run or imported from these projects.

| Edition | OCR | Recording | MCP | Updater | Build and device evidence |
| --- | --- | --- | --- | --- | --- |
| `installer` (default) | on | on | on | on | Unverified |
| `portable_full` | on | on | on | off | Unverified |
| `portable_standard` | off | on | off | off | Unverified |
| `portable_extreme` | off | off | off | off | Unverified |

For the C++ main SHA, [Actions runs](https://api.github.com/repos/hpcex/sniplite_mod/actions/runs?head_sha=64bf47cfba0622dbdeba69a55104c01ac7aeb5ee), [check runs](https://api.github.com/repos/hpcex/sniplite_mod/commits/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee/check-runs) and [commit statuses](https://api.github.com/repos/hpcex/sniplite_mod/commits/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee/status) each returned zero entries. The combined status reported pending with no individual results. The remote listed zero workflows. Missing public evidence establishes neither success nor failure. Historical Zig download sizes do not measure this port or SightParcel.

### Recheck without running reference code

Use an existing read-only Git checkout of the corresponding repository and substitute the full SHA above. Record query dates separately because remote runs and retention change.

```sh
git show -s --format='%H %P %cI %s' "$SHA"
git show "$SHA:LICENSE" | shasum -a 256
git ls-tree -r --name-only "$SHA" -- src/platform/macos .github/workflows
gh api "repos/hpcex/sniplite_mod/actions/runs?head_sha=$SHA" --jq .total_count
gh api "repos/hpcex/sniplite_mod/commits/$SHA/check-runs" --jq .total_count
```

The last two commands apply to the mod commits. No remote reference scripts or executables are prerequisites.

## What is reproducible now

The [fixture record](../../tests/fixtures/README.md) fixes the seed and byte and pixel digests. The [benchmark protocol](benchmark.md) fixes paired trials, milestones and error handling. Local tool verification used an Intel Mac with 8 GiB RAM, macOS 15.8.5, Rust 1.100.1 and Python 3.12.6. The [platform table](../platform-support.md) separates tool evidence from native host evidence.

| Paired measurement | 1920×1080 | 3840×2160 | Reason |
| --- | --- | --- | --- |
| S0 upstream Zig, mod Zig and Windows port, each separate | N/A | N/A | Reference code inspected only |
| B0 same-device system tool | N/A | N/A | No system capture trial |
| SightParcel 0.1.0-dev | N/A | N/A | No desktop host |

No claims about latency, memory, package size, signatures, permissions or capture quality follow from these tool checks.
