# Contributing

English and Chinese are welcome. Start with an observable problem, a minimal synthetic example and an acceptance test. Discuss a proposed change in an Issue before implementation. See [the workflow](WORKFLOW.md) for ownership and exact scope. Automated PR validation currently requires a branch in the upstream repository. Contributors without write access can propose work through Issues.

Use the pinned Rust toolchain and committed lockfile. Run the [local checks](scripts/README.md). Keep the default build headless. Introduce only working workspace members, inherit the root version and disable publishing. Check the full dependency graph, review attribution and document new architectural commitments. Update both READMEs and the platform matrix when user-visible behavior changes.

Report test environment, failures and gaps. Use only synthetic or explicitly redistributable examples with provenance. For sensitive findings follow [security reporting](SECURITY.md).

中文贡献者请先核实任务、负责人和改动范围。认领 Issue 后从最新主分支创建指定分支。提交前检查实际改动及测试结果，注明没有验证的平台。不要上传真实屏幕、私人文档或密钥。
