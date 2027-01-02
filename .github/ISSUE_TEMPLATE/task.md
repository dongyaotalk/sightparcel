---
name: Implementation task
about: Agree on a bounded change and its verification before starting work
title: "[Task] "
---

### Task ID

<lowercase-task-slug>

### Owner

@<assignee>

### Branch

<exact-topic-branch>

### Dependencies

<prior PRs and final commits, or B00 evidence for T01>

### Allowed write files

<one exact repository-relative file per line, including both sides of moves>

### Problem and evidence

<observed problem and reproduction>

### Acceptance criteria

<observable outcomes, failure cases and exclusions>

For Rust changes, replace the prompts with testable outcomes or explain N/A. Rust 变更逐项写明验收结果，不适用时说明原因。

- Data flow / 数据流向 — Who owns each buffer? Why clone? 谁持有缓冲区？为何克隆？
- Type boundaries / 类型边界 — Which states and errors are valid? 如何表达合法状态、缺失与失败？
- Capability contracts / 能力契约 — Which trait and test double exercise failure? 通过什么 Trait 和替身验证失败及清理？
- Resource lifecycle and failure recovery / 资源生命周期与故障恢复 — Who cleans up after a fault? What remains and how can work resume or stop safely? 故障后谁负责清理？应保留哪些数据？如何验证恢复或安全停止？

### Required checks

<merge-check, applicable jobs, device checks and evidence>

### Out of scope

<explicit exclusions>
