# 0009 · Shared pin selections, independent views and bounded quotas

Accepted for T08a. `sightparcel-core` adds a headless pin ownership and view-state model (`pin.rs`) with `#![forbid(unsafe_code)]`, zero external dependencies and no native windows, clipboard access or file I/O. Native floating pin panels belong to T08b (macOS) and T08c (Windows).

## Shared selections and independent views

- `PinSource` holds one immutable compact selection `Pixels` in signed desktop coordinates, the active pixel `crop`, validated `annotations` (with no undo/redo journal) and an optional rendered `Pixels` buffer created once only when visible annotations or a sub-crop require compositing. An unannotated, uncropped pin shares `&self.source` directly with zero extra pixel copies.
- Multiple `Pin` instances share `Arc<PinSource>`. Each `PinView` independently tracks desktop `origin`, `viewport`, clamped `pan`, fixed-point `zoom_bp` (`ZOOM_ONE = 10_000` for `1:1`), `opacity` (`16..=255`) and `visible` state.
- Discrete wheel steps scale by `11/10` per step (clamped to `±40` per burst), snap to `1:1` when crossing `1:1` or landing within `2%` (`±200` bp), and clamp within `[min(5%, initial_fit), min(16x, 16,000 px / longest)]`. Continuous `set_zoom_bp` and `resize_to_fit` clamp without snapping near `1:1`. Moving, zooming, panning, resizing, hiding or changing opacity never mutates `source` coordinates or clones pixel buffers.

## Quotas, deduplication and capture headroom

- `PinQuota` nests inside the shared `Budget` (`CPU_LIMIT = 384 MiB`, verified via `Budget::same`), capping concurrent open plus prepared pins at `MAX_PINS = 12` and deduplicated raw CPU allocations at `PIN_LIMIT = 192 MiB`.
- Each `PinSource` charges its `Pixels` buffers once in `Budget` (via `Pixels`' own `Reservation`) and its metadata once, and charges that exact owned sum once in `PinQuota`'s `192 MiB` sub-budget via RAII `SubByteLease`. Sibling views sharing `Arc<PinSource>` consume one pin slot (`<= 12`) and zero additional raw bytes.
- Six independent 4K UHD canvases (`6 × 33,177,600 = 199,065,600` bytes) fit inside `192 MiB` (`201,326,592` bytes) while a seventh independent 4K canvas (`232,243,200` bytes) fails with `Error::BudgetExceeded` rather than silently evicting existing user pins. The remaining `~185 MiB` of `384 MiB` preserves headroom for a fresh 4K capture and selection while six 4K pins stay open.

## Session arbitration, re-editing and exit

- `PinBoard::prepare_selection` crops only the selected rectangle from a full frame and drops the full frame immediately before returning `PreparedPin`. All `prepare_*` paths bind to a `Session` `Operation` (`generation`, `id`, `epoch`, `Cancellation`); failure calls `Session::fail_preparation` so the capture can retry under a fresh operation after the user frees a slot or chooses another output.
- Publication passes through `Session::commit`. Cancellation, permission revocation, topology changes or late `Editor` mutations before commit reject publication and drop `PreparedPin`, immediately releasing its slot and byte reservations. Already-committed pins survive later captures, revocations and topology changes.
- `re_edit` opens a fresh `Editor` (`version == 0`, empty undo journal) from the pin's compact `source` and saved `annotations` without mutating live pins. `prepare_replace` atomically updates an open pin in place with zero additional pin slots while honestly reserving peak bytes until commit. `close_into_editor` moves a sole-owned `PinSource` into `Editor` with zero pixel copies.
- Closing the last pin referencing a `PinSource`, calling `clear()` or dropping `PinBoard` immediately releases all reservations. `PinBoard` keeps no background recall ring or automatic storage on exit.

## Behavior references

Only behavior was studied; all Rust code and tests are original MIT work with zero new dependencies. The read-only snapshots carry MIT notices for LouieTang and sniplite contributors as recorded in [THIRD_PARTY](../../THIRD_PARTY.md).

- [sniplite `pin.zig`](https://github.com/MrTangLuyao/sniplite/blob/7f5091422ee90d7b1c79917d38185f585f0d0da8/src/capture/pin.zig) and [sniplite_mod `pin.cpp`](https://github.com/hpcex/sniplite_mod/blob/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee/src/cpp/capture/pin.cpp) / [`core_tests.cpp`](https://github.com/hpcex/sniplite_mod/blob/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee/tests/core_tests.cpp) motivate `1:1` wheel-zoom snapping, non-snapping continuous clamping and preserving an `initial_fit` floor below `5%` for wide images.
- [sniplite `macos_pin_test.m`](https://github.com/MrTangLuyao/sniplite/blob/7f5091422ee90d7b1c79917d38185f585f0d0da8/src/platform/macos/macos_pin_test.m) motivates keeping sibling pin panels independent when sharing an image, while SightParcel deliberately omits its implicit `REC_ADD`/`REC_RESTORE` background recall history.
