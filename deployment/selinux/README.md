# NFD worker SELinux policy experiment

Based on NFD v0.20.1, commit `848df700cb6438122b0ede644b4ca6bf2ac4234f`.
Read [the deployment instructions](../../docs/deployment/selinux.md) before use.

This opt-in policy addresses two observed denials on AlmaLinux 10.3:

- Reading `modules.builtin` labeled `modules_dep_t`.
- Reading the local `features.d` directory labeled `kubernetes_file_t`.

Only the worker changes domain. It stays non-root with all capabilities
dropped, a read-only root filesystem and read-only host mounts. The policy
adds a dedicated `nfd_worker_t` domain and a type for the exact local-feature
subtree. It does not grant access to generic Kubernetes host state or modify
ordinary `container_t` permissions. Kernel module files retain distro labels.

The type inherits the host policy's container and networking rules. Effective
permissions can therefore differ between distributions; read-only rootfs and
mounts remain necessary even when the explicit rules grant reads only.

Target validation passed on the AlmaLinux 10.3 test node with SELinux
Enforcing: effective worker confinement, enabled-module discovery, local-input
create/update/remove, policy permission/path checks and reboot persistence.
See [the validation record](VALIDATION.md) for evidence and limits. Other
platforms, optional sources and rollback remain untested. This is an
unpublished experimental policy, not a validated release policy.

Run the policy regression test against a disposable linked policy and its
generated file contexts:

```bash
bash deployment/selinux/test-policy.sh POLICY FILE_CONTEXTS
```

The test reports an explicit skip when an offline base lacks the target's
`kubernetes_file_t`. Run it on the target compiled policy to cover that check.

For Helm-managed NFD, the equivalent worker security context is provided in
`worker-values.yaml`. Do not install another NFD release over the existing
Kustomize deployment merely to use these values.
