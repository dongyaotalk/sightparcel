# Verification commands

Run from the repository root with Git, rustup and Python 3.11 or newer. CI selects Python 3.14.11. The local wrapper selects the compiler from rustup even if another Cargo is on PATH. Install the exact Rust components once if needed.

```sh
rustup toolchain install 1.100.1 --profile minimal --component rustfmt,clippy
bash scripts/check.sh
```

On Windows use `pwsh -File scripts/check.ps1`. On an 8 GB Intel Mac set `export CARGO_BUILD_JOBS=1` before building. For separate steps with the pinned Rust toolchain active, run the following.

```sh
cargo metadata --locked --format-version 1 --no-deps
cargo fmt --all -- --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
python3 -m unittest discover -s scripts/tests
git diff --check
git diff --cached --check
```

The separate dependency audit uses `cargo deny --locked --all-features check` with cargo-deny 0.22.2 and network access to RustSec. Record the database commit and timestamp. Review unused permissions and check notices before adding a dependency. Lint workflow changes with `actionlint .github/workflows/*.yml`.

## Scope and PR

From a branch based on current origin/main, save only the approved file lines in a private file outside the checkout. Replace the example path and PR number.

```sh
python3 scripts/check_scope.py /path/to/approved-files.txt
python3 scripts/check_scope.py /path/to/approved-files.txt --head HEAD
python3 scripts/check_pr_contract.py 42
```

The first command includes untracked, non-ignored files. The second checks committed changes only. The last requires a current origin/main, the pushed head and GitHub CLI read access. For policy changes use the trusted base copy of the scripts. Local checks cannot substitute for a current test merge.

## Hooks reserved for later tasks

- T03 supplies `docs/protocol/schema/`, `scripts/requirements-schema.txt`, `scripts/check_schema.py` and its tests together. Review the wheel hashes before explicitly running `bash scripts/check.sh --bootstrap-schema` or `pwsh -File scripts/check.ps1 -BootstrapSchema`. Otherwise use a previously reviewed `.venv-schema`. The same interpreter runs the no-argument validator and unittest discovery. Bootstrap uses only the standard library.
- T02m supplies `bash scripts/build_macos.sh --target TARGET [--run-tests] [--feature ocr] [--feature recording]`. Lite is the default. Reject unknown and unimplemented options. Enable tests only for the native architecture.
- R01 supplies `python3 scripts/check_release.py`, its tests and a preview report. From the checkout root compare HEAD with `CANDIDATE_SHA`. Emit a single JSON object with the full `candidate` and `status` of `GO` only on success. Reject missing evidence and mismatches with a nonzero exit. No release is performed.
