# 0003a · Ordinary PNG output

Accepted for T02. `sightparcel-artifact` depends on [core](0003-core-pixel-contract.md) and the [reviewed registry packages](../../THIRD_PARTY.md#t02-cargo-dependencies). Both libraries are default workspace members and forbid unsafe code.

## One encoding

Call `encode_png` in preparation with the matching operation and an immutable, already cropped `Pixels`. The returned `EncodedPng` retains the ticket and a reservation for the full output capacity. Its `bytes()` borrows the result for an in-memory transfer. A file uses `save_new`. There is no public decoder, directory protocol, metadata channel or clipboard API.

For a row stride of W bytes and height H, set N to `(W + 1) × H`. Reserve `N + ceil(N / 8) + 4096` bytes up to 160 MiB. Write into a fixed slice. Refuse excess bytes even if a future encoder expands more than expected. Reserve three rows, a 64 KiB chunk and a 2 MiB codec allowance while encoding and checking. The pinned streaming encoder uses three row buffers, no filter and level 1 DEFLATE. Decoding follows encoding, reuses the allowance and reads one row at a time. Revisit these assumptions on dependency changes.

Validate the signature and every chunk length, type, CRC and position. Require exactly one matching non-interlaced RGBA8 IHDR, one perceptual sRGB, one or more nonempty IDAT chunks of at most 64 KiB each and an empty IEND at EOF. Compare decoded rows against the canonical selection before exposing bytes. This check is private to locally generated output. Independent external readback remains a device requirement.

## New files only

- The destination must be a new name in an existing controlled local directory with stable ancestors, reliable open-file identity and atomic hard links. Reject a directly linked parent, including Windows reparse points. The host must exclude hostile changes to ancestors and staging names. Other writers can race for the final name.
- Create a new, exclusive `.sightparcel-*.tmp` sibling (Unix mode 0600) and retain its open handle. Write bounded pieces, synchronize the file and check identity against the staging name. The sibling guarantees the same volume. Random names minimize collisions. Exclusive creation establishes ownership.
- The one permitted action is `std::fs::hard_link` to the final name. It publishes the prepared bytes without replacing a file. Propagate collisions and unsupported filesystem errors. Never retry with a rename, a copy to the final path or an existence check.
- Drop the staging link on ordinary exits only if a fresh check still identifies the regular file held open. Leave replacements and uncertain names alone. A crash, lost identity or cleanup error can leave a temporary sibling. A successful link remains a successful publication. Directory crash durability is outside this contract.

Path-based identity checks cannot defend against an attacker swapping names between check and use. Exclude adversarial or network directories and volumes without reliable file IDs, including ReFS where the identity helper cannot compare the full 128-bit ID. This design targets controlled local APFS and NTFS use. Broader filesystem support needs separate evidence.
