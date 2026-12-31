# Synthetic preview screenshots

All screenshots in this directory are original, reproducible SightParcel renderings produced strictly from SightParcel's real macOS AppKit views and Rust PNG encoder (`sightparcel-ffi` / `sightparcel-artifact`) over an original vector geometry study card (`960 × 600` sRGB). No live desktop pixels, personal files, third-party artwork, or reference-project assets were captured or reused.

## Files

| File | Dimensions | Bytes | SHA-256 | What it shows |
| --- | --- | ---: | --- | --- |
| [macos-capture.png](macos-capture.png) | `960 × 600` | `85,916` | `fd852bdb6ea4e8293613c994bac6ee384bfc9878e81a2d9a1a9a4f57ae7e3e14` | SightParcel `SelectionView` (`Overlay.swift`) on macOS showing a `640 × 360 px` selection cutout over an original synthetic geometry sheet, live dimension badge, and native AppKit action toolbar (`Cancel`, `Edit`, `Pin`, `Copy HEX`, `Copy RGB`, `Save PNG…`, `Copy`) |
| [macos-pin.png](macos-pin.png) | `960 × 600` | `156,329` | `d84166cb97d934b98377c8feedc30e2f75c78d54512ab6a3a9e5e4be1a6df025` | SightParcel `EditorCanvas` displaying Rust-rendered (`sightparcel-core` 1/16-px) rectangle and arrow annotations alongside a macOS floating pin view sharing the same immutable source (`2 pins / 1 source`, zero extra source bytes) |

## Integrity and platform honesty

- Both PNGs are encoded through SightParcel's own canonical Rust PNG pipeline and verified by [scripts/check_release.py](../../scripts/check_release.py) to contain strictly `IHDR`, `sRGB` (Perceptual), `IDAT`, and `IEND` chunks with valid CRCs and zero `tEXt`, `iTXt`, `zTXt`, `eXIf`, `tIME`, or `iCCP` metadata chunks.
- **No Windows or Linux screenshots exist in this directory** because `Windows 11 x64` (`T02w`–`T09c`) and `Linux` (`T14`) hosts are not yet implemented or verified on physical hardware. `scripts/check_release.py` rejects any `windows-*.png` or `linux-*.png` file while those platforms remain `Unverified` in [platform-support.md](../platform-support.md).
