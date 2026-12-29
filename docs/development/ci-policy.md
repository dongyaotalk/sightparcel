# Verification policy

## P0 · Every PR and push to main

[CI](../../.github/workflows/ci.yml) has no global path filter. It uses separate policy and test checkouts. For a PR the policy comes from B, and the test tree is M with parents B and H. On main the accepted commit supplies both trees. The initial push uses the full file list. Actions use immutable revisions, read-only permissions and no persisted checkout credentials.

- `contract` runs on PRs only. It compares paginated GitHub JSON with the local NUL-delimited Git diff and verifies assignment, task, scope, branch, base and head. Only this read-only validation step receives an API token. It never executes code from the test tree.
- `plan` classifies actual changes and the tracked tree, including first appearances. Missing tool sets, malformed input and unexpected links fail. Unknown paths conservatively include the applicable platform jobs.
- `core` checks workspace metadata, version inheritance, default members, Rust formatting, Clippy, tests, Python policy and available schema tests. It runs cargo-deny 0.22.2 against the locked all-feature graph using the base configuration and records the fetched RustSec revision and date. A failed fetch blocks verification.
- `merge-check` always inspects all three jobs and the six P1 results. Required jobs must succeed. Only a known inapplicable job may be skipped. Missing results, cancellation, neutral status and failure block the gate.

Changes to the workflows themselves still require human review. A repository-local check cannot independently secure itself against a malicious writer. Verify the actual Actions app, run event, full SHA and active main rules before merging. Never accept an unrelated check with the same name.

## P1 · Filesystems and hosts

[Platform checks](../../.github/workflows/platform.yml) are reusable. Pure documentation outside the protocol can omit P1. Changes to shared code, manifests, lockfile, schema, tests or unknown files run all existing relevant targets.

| Job | Trigger and responsibility |
| --- | --- |
| `fs_windows`, `fs_macos` | Start with the first artifact package even without a GUI. Test default and minimal modes separately. Test the CLI once present. |
| `win` | Windows package on x64 MSVC, default build and native tests plus enabled features. |
| `mac_x64`, `mac_arm64` | First Mac host or FFI and relevant shared changes. Build both architectures. Run harnesses only on native architecture. |
| `linux` | Native package after the Linux host is introduced. |

T02 requires PNG round-trip and no-overwrite tests in both modes. T03 adds root containment, links, reparse points and uncommitted directory rejection. Where an OS capability is unavailable, test the explicit refusal and record it. Never present native builds as physical device results.

## P2 and P3

Longer performance, fuzz and manual hardware checks require separate scheduling and evidence. [P3](../../.github/workflows/release-check.yml) is dispatched explicitly from main for an approved full commit on main. The wrapper verifies ancestry, checkout, support matrix, report and JSON verdict. It fails until the release checker exists. It grants no publication permissions. P3 is independent of the ordinary merge gate.
