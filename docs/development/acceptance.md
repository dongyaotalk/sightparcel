# Acceptance and evidence

## Bootstrap

Verify the root commit belongs to main, its GitHub Actions push succeeded, the claimed label exists and the active main policy matches [the workflow](../../WORKFLOW.md). Record actual job names, the Actions source and protection readback. This is the sole task without an earlier PR. T01 must recheck that evidence before claiming a task.

## First device

Use a synthetic diagram with a one-pixel grid, alpha transitions, known colors and a changing frame number. Record the exact tested commit and build, OS, CPU, RAM, display setup, permission state, clock and toolchain. Start with a single physical display on Intel macOS or Windows 11 x64. Test static and moving content in separate groups of at least 30 normal warm triggers per resolution.

1. Trigger, acquire, select and paste into another application. Decode and compare dimensions and pixels externally. Save a new PNG and repeat the comparison.
2. Verify denied and revoked permission, Esc before commit, late completion, existing destinations and clipboard failures. Record intentional fault cases separately.
3. Confirm that no unselected frame remains reachable. Measure steady and peak resources, including native allocations. At hardening, repeat capture, cancel, copy and close 100 times.
4. Record successes divided by all normal triggers. Timeouts, partial copies, wrong pixels and external readback failures remain in the denominator. Use nearest-rank p50 and p95 on successes only. With no successes record N/A.

Each required group needs all normal attempts to succeed. Unexplained failures, wrong pixels, retained full screens, unauthorized side effects and actions after a winning cancellation block acceptance. Fix and retest the full group. Record any post-merge behavior change against the final squash commit.

## Candidate targets

These are goals, with no measurements yet. For 1080p and 4K respectively, aim for p95 at most 120/180 ms from hotkey to frozen overlay and 150/300 ms from selection to external clipboard readback. Measure file output separately. Cold startup targets p95 at most one second. Track idle polling, memory, copy count and frame intervals. Document and obtain acceptance of any timing shortfall independently of functional results.

For a preview, test reopening, changing an arrow, exporting flattened pixels and reading the directory independently. Exchange in both directions before claiming two-platform compatibility. Keep untested configurations out of the supported set.
