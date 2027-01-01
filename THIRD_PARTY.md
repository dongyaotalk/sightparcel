# Sources and dependency ledger

## SightParcel macOS artwork

The viewfinder and curled note were designed for SightParcel. The large
representations in `hosts/macos/Resources/SightParcel.icns` come from an
image generated with OpenAI image generation from a text description.
The small representations use separately drawn vector paths for legibility.
`SightParcelTemplate.svg` is a hand-authored monochrome menu bar variant.
The artwork uses the repository's MIT license. No third-party artwork, font,
or reference-project asset was included. The fallback viewfinder is a system
symbol resolved by AppKit at runtime.

## Reference only

**Standing project rule:** External reference repositories (`MrTangLuyao/sniplite` and `hpcex/sniplite_mod` under MIT; `MMFoundation/OhMyShot` and `sw33tLie/macshot` under GNU GPL v3) are permanently read-only behavioral and measurement references kept outside this repository across all tasks. Inspect them only to study observable behavior, measurement methodology, edge cases and independent test expectations; never copy, translate line-for-line, vendor or import code, shaders, scripts, tests or assets from them. They are neither build inputs nor submodules, and SightParcel remains strictly MIT-licensed. The four `sniplite`/`sniplite_mod` commits carry matching MIT license text (SHA-256 `344e761064930e185d17e436ea7f0c5d14876d2c1c627fdadd78f08a7d7f2589`, copyright 2026 LouieTang and 2026 sniplite contributors); the two `OhMyShot`/`macshot` snapshots carry matching GNU GPL v3 license text (SHA-256 `3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986`).

| Repository and fixed commit | Files inspected or selected for study | Question for independent tests |
| --- | --- | --- |
| [MrTangLuyao/sniplite](https://github.com/MrTangLuyao/sniplite/tree/7f5091422ee90d7b1c79917d38185f585f0d0da8) · `7f5091422ee90d7b1c79917d38185f585f0d0da8` (MIT) | `build.zig`, `src/platform/macos/macos_capture.m`, `macos_permissions.m`, `macos_pin_test.m` | Does revocation stop capture and release native resources? |
| [hpcex/sniplite_mod, Zig parent](https://github.com/hpcex/sniplite_mod/commit/f38ddfcd957da127a1d5516b2d7c303cc4cbbb81) · `f38ddfcd957da127a1d5516b2d7c303cc4cbbb81` (MIT) | `src/capture/session.zig`, `src/annotation_test.zig` | Do double-click and cancellation have unambiguous outcomes? |
| [hpcex/sniplite_mod, Windows port](https://github.com/hpcex/sniplite_mod/commit/064302e487a0feacb2f7c3416a10c85feb9f1f06) · `064302e487a0feacb2f7c3416a10c85feb9f1f06` (MIT) | `CMakeLists.txt`, `tests/core_tests.cpp` | Which checks belong in a platform-independent core? |
| [hpcex/sniplite_mod, C++20 snapshot](https://github.com/hpcex/sniplite_mod/tree/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee) · `64bf47cfba0622dbdeba69a55104c01ac7aeb5ee` (MIT) | `src/platform/windows/win_capture.cpp`, `src/cpp/graphics/cpu.cpp`, `src/cpp/capture/stitcher.cpp` | Do pixel operations match a scalar reference and reject ambiguous overlaps? |
| [MMFoundation/OhMyShot](https://github.com/MMFoundation/OhMyShot/tree/7daa8fbe92b5fff61188f232c6b65641c2b6ef25) · `7daa8fbe92b5fff61188f232c6b65641c2b6ef25` (GPL-3.0, strictly Reference only) | `Docs/perf.md`, `Packages/OhMyShotKit/Sources/OMSCapture/Overlay/OverlayController.swift` | How should overlay visibility, frozen-frame arrival, and actual interactivity be timed separately without counting an empty overlay? |
| [sw33tLie/macshot](https://github.com/sw33tLie/macshot/tree/01bff4022cfd67945d59bf0891dc6ef93c772801) · `01bff4022cfd67945d59bf0891dc6ef93c772801` (GPL-3.0, strictly Reference only) | `macshot/Capture/ScreenCaptureManager.swift`, `macshot/AppDelegate.swift` | How does multi-display `SCScreenshotManager` ordering behave under `replayd` queuing, and why must unverified cross-display timing fail closed? |

[Upstream license](https://github.com/MrTangLuyao/sniplite/blob/7f5091422ee90d7b1c79917d38185f585f0d0da8/LICENSE) · [Port license](https://github.com/hpcex/sniplite_mod/blob/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee/LICENSE) · [OhMyShot GPL-3.0 license](https://github.com/MMFoundation/OhMyShot/blob/7daa8fbe92b5fff61188f232c6b65641c2b6ef25/LICENSE) · [macshot GPL-3.0 license](https://github.com/sw33tLie/macshot/blob/01bff4022cfd67945d59bf0891dc6ef93c772801/LICENSE). Upstream downloads, CI history, package size and performance do not establish any result for this project.

## Adopted or adapted

None. Before importing anything, record the source URL, revision, exact source and destination files, changes, author, license and required notices. Preserve applicable copyright and permission text. Check rights for each asset, font, SDK and model separately.

### T01 source verification

The four pinned Git blobs for `LICENSE` have identical SHA-256 `344e761064930e185d17e436ea7f0c5d14876d2c1c627fdadd78f08a7d7f2589`. In addition to the upstream and main links above, see the [Zig parent license](https://github.com/hpcex/sniplite_mod/blob/f38ddfcd957da127a1d5516b2d7c303cc4cbbb81/LICENSE) and [initial C++ port license](https://github.com/hpcex/sniplite_mod/blob/064302e487a0feacb2f7c3416a10c85feb9f1f06/LICENSE). The [baseline](docs/development/baseline.md) records the source differences, four build configurations and remote check evidence. No reference executable, script, model or example was run or embedded.

## Original work and tooling

The project-specific libraries, tests, workflows and documentation are original SightParcel work. At bootstrap the lockfile contained only `sightparcel-core`. GitHub Actions and cargo-deny are verification tools, pinned in [CI](.github/workflows/ci.yml).

The [fixture generator and patterns](tests/fixtures/README.md), [trial summarizer](scripts/bench_capture.py) and regression tests are original MIT work. The tools use only Python's standard library, including its zlib interface. They add no packaged dependencies or production decoder. The generated files remain temporary.

For new dependencies review the actual locked graph, target and feature combinations, purpose, alternatives, build cost, binary size, provenance, SPDX expressions and notices. Review each AND obligation and the selected OR branch. [Policy](deny.toml) applies to unpublished members as well. Exceptions require a separate decision and governance review.

## T02 Cargo dependencies

`sightparcel-core` has no dependencies. `sightparcel-artifact` links it locally and pins three direct registry packages. The [lockfile](Cargo.lock) records all edges, crates.io sources and SHA-256 checksums. All 15 registry archives matched the lockfile during review. The default and no-default-feature artifact graphs agree on Intel and ARM macOS and x64 MSVC Windows.

- `png` provides streaming write and readback without a general image processing stack or native codec. `crc32fast` already appears under `png` and checks each emitted chunk explicitly. This avoids maintaining our own CRC implementation.
- `same-file` compares an open staging handle with the current file on Windows and Unix. A random name alone cannot prove ownership. This avoids hand-written platform bindings. See the [scope of the file guarantees](docs/decisions/0003a-png-output.md).
- Select MIT wherever offered, including the legacy `Unlicense/MIT` choice. The optional locked Zlib package retains its own terms. No policy exceptions, vendored sources or native compression libraries were added.

| Package and version | Use and resolved features | Published license expression |
| --- | --- | --- |
| png 0.18.1 | Direct, defaults disabled | MIT OR Apache-2.0 |
| crc32fast 1.5.6 | Direct and via png/flate2, default, std | MIT OR Apache-2.0 |
| cfg-if 1.0.5 | crc32fast, no features | MIT OR Apache-2.0 |
| bitflags 2.13.2 | png, no features | MIT OR Apache-2.0 |
| fdeflate 0.3.7 | png, no features | MIT OR Apache-2.0 |
| flate2 1.1.11 | png, default, any_impl, miniz_oxide, runtime_detection, rust_backend | MIT OR Apache-2.0 |
| miniz_oxide 0.8.9 and 0.9.1 | png and flate2 respectively, both default, simd, simd-adler32, with-alloc | MIT OR Zlib OR Apache-2.0 |
| adler2 2.0.1 | Both miniz_oxide versions, no features | 0BSD OR MIT OR Apache-2.0 |
| simd-adler32 0.3.10 | Both miniz_oxide versions and fdeflate, default, const-generics, std | MIT |
| zlib-rs 0.6.10 | Optional flate2 edge, lock metadata lists rust-allocator and std. Inactive in the tested build graphs | Zlib |
| same-file 1.0.6 | Direct, no features | Unlicense/MIT |
| winapi-util 0.1.11 | Windows only, same-file, no features | Unlicense OR MIT |
| windows-sys 0.61.2 | Windows only, winapi-util, default, Win32, Win32_Foundation, Win32_Storage, Win32_Storage_FileSystem, Win32_System, Win32_System_Console, Win32_System_SystemInformation | MIT OR Apache-2.0 |
| windows-link 0.2.1 | Windows only, windows-sys, no features | MIT OR Apache-2.0 |

The two incompatible minor lines of `miniz_oxide` produce a duplicate warning and add compile cost. Recheck when upstream requirements converge. Review with `cargo metadata --locked --format-version 1`, `cargo tree --locked --target all` and the [locked audit](scripts/README.md). The local cargo-deny 0.22.2 review used RustSec `a55cc7fefab101e5223852f9110e3f61692a139b` dated 2026-12-29T12:35:32+01:00. Each CI run records its own database revision.

No separate NOTICE files were found in the locked archives. When distributing, include the complete applicable MIT copyright and permission texts from each archive, including the upstream credits in both miniz_oxide releases. Use `LICENSE-MIT`, `LICENSE-MIT.md`, `license-mit` or the simd-adler32 `LICENSE.md` as supplied. Preserve the zlib-rs `LICENSE` in any source redistribution, mark changes and credit the actual origin. Reconcile shipped packages and notices again at packaging.

A local cost probe on Intel macOS 15.8.5 with Rust 1.100.1, one job and a fresh target directory took 1.25 s for the core release library, then 22.77 s to add the artifact library and its dependencies from cached archives. Two unstripped `rustc -O` probes linked a one-pixel selection and session, then the same path with PNG encoding and file publication reachable. Their sizes were 450,904 and 708,328 bytes (+257,424). These single observations cover a development build only. No host, installer, Windows size or runtime performance is implied.

## T02m macOS host and ABI

At T02m the unpublished MIT member `sightparcel-ffi` has only two local dependencies, `sightparcel-core` and `sightparcel-artifact` with default features disabled. That stage retained the T02 registry graph, package versions, features and notice obligations. See T07b for the current directory feature. The C declaration, Swift host, test code and build script are original. No reference source, assets, Swift packages or binary SDKs were added.

The host uses the installed macOS SDK through Xcode. AppKit owns the UI and pasteboard, ScreenCaptureKit supplies one screenshot, Carbon registers the shortcut, and Core Graphics handles pixel conversion. Foundation, Core Video and Uniform Type Identifiers support host operations. The device probe also uses QuartzCore and ImageIO. The Intel Rust static library reported `-lSystem -lc -lm`. The build reads the actual list for each target. Apple system frameworks and SDK tools remain system components under their own terms. No SDK files are copied into the bundle. Recheck linked components and distribution obligations before packaging.

## T03 CaptureArtifact 0.1 dependencies

`sightparcel-artifact` gates directory hashing behind its default `directory` feature (`default = ["directory"]`, `directory = ["dep:sha2"]`). `sightparcel-ffi` disables default features on `sightparcel-artifact`, and explicitly enables `directory` starting in T07b. The standalone artifact build with `--no-default-features` still excludes `sha2`. JSON parsing, manifest validation and directory handling are original safe Rust (`#![forbid(unsafe_code)]`) with no additional crates.

- `sha2 0.10.9` (`default-features = false`) supplies a reviewed SHA-256 implementation with runtime CPU dispatch (`cpufeatures`) instead of maintaining a hand-written cryptographic hash. Select MIT on every dual-licensed crate.

| Package and version | Use and resolved features | Published license expression |
| --- | --- | --- |
| sha2 0.10.9 | Direct optional (`directory` feature), defaults disabled | MIT OR Apache-2.0 |
| digest 0.10.7 | sha2, block-buffer, core-api | MIT OR Apache-2.0 |
| block-buffer 0.10.4 | digest, no features | MIT OR Apache-2.0 |
| crypto-common 0.1.7 | digest, no features | MIT OR Apache-2.0 |
| generic-array 0.14.7 | crypto-common, block-buffer, no features | MIT |
| typenum 1.20.1 | generic-array, no features | MIT OR Apache-2.0 |
| version_check 0.9.5 | generic-array build dependency | MIT/Apache-2.0 |
| cpufeatures 0.2.17 | sha2 on x86/x86_64/aarch64, no features | MIT OR Apache-2.0 |
| libc 0.2.192 | cpufeatures on Linux/Android/Apple aarch64 only, defaults disabled | MIT OR Apache-2.0 |

The schema verification hook in `scripts/requirements-schema.txt` pins one pure-Python universal wheel for developer and CI verification (not linked into Rust or desktop builds):

- `fastjsonschema 2.22.3` (`fastjsonschema-2.22.3-py3-none-any.whl`, SHA-256 `f670b443830b75aca3f00b75949efa20f4b2a80302ec7a21505c28dd54cffd43`, `BSD-3-Clause`, zero runtime dependencies). Used only inside `.venv-schema` by `scripts/check_schema.py` and `scripts/tests/test_schema.py`.

Local `cargo deny --locked --all-features check` (`cargo-deny 0.22.2`) passed with `advisories ok, bans ok, licenses ok, sources ok` using RustSec `3231c6234257742c4c9db43aa07cf9eaad7f9279` dated `2026-12-30T13:50:10+01:00`. No license exceptions or duplicate versions were added beyond the existing `miniz_oxide` pair from T02. Preserve the MIT copyright and permission texts from each new locked RustCrypto/libc archive when distributing default-feature builds.

## T04 CLI package

`sightparcel-cli` (`crates/capture-cli`) is an original MIT headless workspace member depending only on local `sightparcel-core` and `sightparcel-artifact` (plus already-locked `png = "=0.18.1"` as a dev-dependency for test fixtures). No third-party crates, license exceptions or notice changes were added. Re-verified with `cargo deny --locked --all-features check` (`cargo-deny 0.22.2`, RustSec `3231c6234257742c4c9db43aa07cf9eaad7f9279`, `2026-12-30T13:50:10+01:00`).

## T07b macOS editor

The FFI member now requests the existing `sightparcel-artifact/directory` feature explicitly with defaults still disabled. On Intel macOS the additional linked graph consists of the already locked T03 packages `sha2`, `cpufeatures`, `digest`, `block-buffer`, `crypto-common`, `generic-array`, `typenum` and build dependency `version_check`. The T03 license choices and notice obligations above now apply to the Mac host as well. No new package, license exception, SDK, asset or Swift package is needed.

For editor behavior, the upstream snapshot above at `7f509142` provided examples of changing and undoing earlier strokes in `src/annotation_test.zig`. The C++ snapshot at `64bf47cf` describes ordered layer history in `src/cpp/editor/history.hpp` and annotation state in `src/cpp/editor/annotation.hpp`. These were read-only references. All new AppKit controls, bridge code and tests are original. No source or assets were transplanted.

## T08b macOS floating pins

T08b adds no Cargo crates, Swift packages, system SDK redistributions, binary dependencies or license exceptions. The locked workspace dependency graph and notice obligations remain identical to T07b (`cargo deny --locked --all-features check` verified).

Under the standing read-only rule above, `src/platform/macos/macos_io.m`, `src/platform/macos/macos_pin_test.m` and `src/capture/pin.zig` in `MrTangLuyao/sniplite` (`7f509142`) plus `src/cpp/capture/pin.hpp` and `src/cpp/capture/pin.cpp` in `hpcex/sniplite_mod` (`64bf47cf`) were inspected solely for observable floating-pin interaction behavior (wheel zoom, opacity stepping, double-click options and explicit clipboard pinning). All C ABI 1.2 bindings (`crates/capture-ffi`), AppKit `PinPanel`/`PinManager` implementation, and C/Swift/device harnesses are original SightParcel MIT work with zero source or asset reuse.

## T09b macOS display mapping and color clipboard

T09b adds no Cargo crates, Swift packages, system SDK redistributions, binary dependencies or license exceptions. The locked workspace dependency graph and notice obligations remain identical to T07b/T08b (`cargo deny --locked --all-features check` verified). All C ABI 1.3 display/timing/color bindings (`crates/capture-ffi`), AppKit topology normalization, isolated text clipboard publication (`Clipboard.publishText`), and C/Swift/device harnesses are original SightParcel MIT work with zero reference code or asset reuse.

## R01 developer preview candidate

R01 (`macos-intel-source-preview`) adds no Cargo crates, Swift packages, Python runtime dependencies, binary SDKs, or license exceptions (`Cargo.toml` and `Cargo.lock` are unchanged). `scripts/check_release.py` and `scripts/tests/test_check_release.py` use only Python 3.11+ standard library modules. The synthetic macOS screenshots (`docs/screenshots/macos-capture.png` and `docs/screenshots/macos-pin.png`) are original MIT SightParcel renderings produced strictly from SightParcel's real AppKit views and Rust PNG encoder over original vector geometry with zero metadata chunks and zero third-party or reference assets. Re-verified with `cargo deny --locked --all-features check` (`advisories ok, bans ok, licenses ok, sources ok`).

## R03 approved version (Phase A)

R03 Phase A promotes `[workspace.package] version` in `Cargo.toml` from `0.1.0-dev` to `0.1.0-preview.1` and updates only the four local workspace member entries (`sightparcel-core`, `sightparcel-artifact`, `sightparcel-cli`, `sightparcel-ffi`) in `Cargo.lock`. No third-party Cargo crates, crate versions, feature flags, Swift packages, Python wheels, SDK files, assets, or license exceptions were added or changed. The external reference repositories remain strictly **Reference only** outside this repository. Re-verified with `cargo deny --locked --all-features check` (`advisories ok, bans ok, licenses ok, sources ok`); full third-party license text bundling remains required before any separately authorized binary distribution.

## T10 · Scrolling capture

The behavioral reference for manual scroll, overlap validation and refusal on uncertainty was the MIT [sniplite_mod C++ snapshot](https://github.com/hpcex/sniplite_mod/tree/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee) listed above, specifically the behavior associated with `src/cpp/capture/stitcher.cpp`. Reference only. No code, comments, media, fixtures or binaries were transplanted. The row patterns, geometry, colored bands, sticky header and periodic test page are original SightParcel fixtures under this repository's MIT license. Apple system frameworks and the system font are used through the host SDK. No SDK files, fonts, new packages or model assets are distributed.

## UX01 · macOS selection controls

UX01 adds no Cargo crates, Swift packages, system SDK redistributions, fonts, binary dependencies, or license exceptions (`Cargo.toml` and `Cargo.lock` are unchanged). Under the standing read-only rule above, the MIT [sniplite_mod Zig parent](https://github.com/hpcex/sniplite_mod/commit/f38ddfcd957da127a1d5516b2d7c303cc4cbbb81) and [sniplite_mod C++ snapshot](https://github.com/hpcex/sniplite_mod/tree/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee) were consulted strictly as read-only behavioral references for selection drag, double-click confirmation, and cancellation edge cases; an external user-supplied Xnip capture photograph kept strictly outside this repository was reviewed visually only for high-level selection HUD layout hierarchy (top-left dimension badge, bold corner brackets, top-right circular quick Pin, and bottom-centered toolbar). No source code, comments, icons, sampled brand colors, fonts, photographs, or assets were copied or transplanted. All AppKit/CoreAnimation selection controls, diagonal cursors, `15 × 15` pixel magnifier, coordinate helpers, and tests are original SightParcel MIT work.

## UX02 · macOS capture toolbar

UX02 adds no Cargo crates, Swift packages, redistributed SDKs, fonts, binary dependencies, or license exceptions (`Cargo.toml` and `Cargo.lock` are unchanged). The Xnip capture photograph documented above remained a visual interaction reference for action grouping, spacing and toolbar placement. All status menu, toolbar, icon selection, localization, accessibility controls and tests are original SightParcel MIT work. System symbols are resolved through AppKit at runtime. No reference source or asset was copied.
