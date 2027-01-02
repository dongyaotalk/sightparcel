# SightParcel repository instructions

Read [README](README.md), [WORKFLOW](WORKFLOW.md), [architecture](docs/architecture.md), [roadmap](docs/roadmap.md) and applicable decisions. Respond in the contributor's language. Check Git status, origin and the authenticated account. Preserve all existing work.

## One task at a time

- Bootstrap is the sole initial main commit. Every later change needs explicit task authorization and an earlier open, assigned, claimed Issue. Check existing work, dependencies, exact branch and approved paths before editing. T01 verifies the first push and active protections directly.
- Work from current origin/main on the declared branch. Include both sides of moves and copies. Obtain approval for additional paths and update the Issue before widening scope. Keep governance tasks separate and use the trusted base policy.
- Keep reference checkouts read-only and outside the repository. Record source paths, revisions, attribution and license obligations in [THIRD_PARTY](THIRD_PARTY.md). Use synthetic inputs. Keep credentials, real captures, private documents, personal paths and temporary results out of Git.
- Keep unsafe code out of the core. Check peak buffer use, lifetime, cancellation and output ownership. Keep host permissions and OS handles in their platform layer. Never silently overwrite a file or claim support without evidence.

- Apply the [Rust acceptance criteria](WORKFLOW.md#rust-acceptance) from issue design through PR review. Explain ownership and each changed `.clone()`. Use data-carrying enums, `Option` and `Result`. Never use `.unwrap()` in business logic or at external input boundaries. Define or reuse a trait before integrating a replaceable dependency and test failures through a double implementing that same trait. For resource lifecycle and failure recovery, test cleanup, data integrity and safe retry, resumption or shutdown after an injected fault. Cite evidence or explain inapplicability for each criterion.

## Verify and stop

Run focused tests, the [local checks](scripts/README.md), the exact scope check and staged diff review. On Intel Macs with 8 GB of memory set `CARGO_BUILD_JOBS=1`. Use explicit native packages and targets. Report actual test results and limitations separately from CI and physical-device evidence. Keep both READMEs and the support table accurate.

Push only the approved branch. Recheck the current task, base, head, test merge, required jobs and authorizations before an approved squash merge. Never bypass protections. Verify the resulting main push. Do not start another task, change permissions, sign, tag, release or distribute artifacts without explicit approval.
