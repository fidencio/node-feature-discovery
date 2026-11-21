---
title: "SELinux"
layout: default
sort: 7
---

# Confined worker on SELinux hosts

This experimental, opt-in deployment targets the read denials observed with
NFD v0.20.1 on AlmaLinux 10.3. The default deployment is unchanged. Host policy
installation is a node-administration action and must finish on every selected
node before assigning the new domain to the worker.

The worker remains non-root, with `privileged: false`, all Linux capabilities
dropped, `allowPrivilegeEscalation: false`, `RuntimeDefault` seccomp, a read-only
root filesystem and read-only host mounts. The master and garbage collector
keep their existing contexts and permissions. Topology-updater and alternate
feature sources need separate verification.

The dedicated `nfd_worker_t` domain can read kernel module metadata without
relabeling it. The exact
`/etc/kubernetes/node-feature-discovery/features.d` subtree receives
`nfd_local_feature_t`. NFD can read/watch that input and cannot write it. The
added rules grant no generic `kubernetes_file_t` read access, no module loading,
and no sysfs writes. They neither use `spc_t` nor add rules to `container_t`.
The domain inherits host container-policy rules, so its aggregate permissions
must still be checked on the deployment's actual host policy.

Basic discovery reads are explicit in the module rather than assumed to be
inherited from `container_domain`: image and projected files; PCI/CPU/DMI/NUMA,
hugepage and storage sysfs attributes; CPU-online state; procfs CPU/swap and
loaded-module data; the kernel-version sysctl; module metadata; boot kconfig;
host os-release/library paths; SELinux enforcement state; and the runtime's
cgroup metadata. The additional rules are read-only and source-specific
policy queries cover those types. Hosts with differently labeled paths need
their actual labels and any AVCs reviewed before declaring full discovery.

The worker does not traverse the host's `/etc/kubernetes` parents to reach
local inputs: `features.d` is bind-mounted as a leaf below the projected
worker ConfigMap mount. Searching image/projected directories and the
`nfd_local_feature_t` directory is sufficient for that layout; no generic
`kubernetes_file_t` directory-search grant is added. Keep that mount layout
when using this policy.

## Install on the test node

Run these commands on the AlmaLinux node, from this source checkout. This
changes policy and only the local-feature subtree's labels; it does not reset
hardware or change any GPU binding or mode.

```bash
sudo dnf install -y policycoreutils-python-utils setools-console
mkdir -p "$HOME/nfd-selinux-results"
sudo ls -ldZ /etc/kubernetes/node-feature-discovery/features.d \
  > "$HOME/nfd-selinux-results/features-label-before.txt"
sudo semodule -i deployment/selinux/nfd-worker.cil
sudo install -d -m 0755 /etc/kubernetes/node-feature-discovery/features.d
sudo restorecon -RFv /etc/kubernetes/node-feature-discovery/features.d
sudo matchpathcon -V /etc/kubernetes/node-feature-discovery/features.d
getenforce
sudo semanage permissive -l
```

Expected: `nfd_local_feature_t:s0`, `Enforcing`, and no permissive
`nfd_worker_t`. Only relabel the named subtree. Do not relabel `/etc/kubernetes`
or `/usr/lib/modules` recursively.

The label is persistent in the installed file-context policy. Existing child
files are migrated by this `restorecon`. Host feature producers should create
files in this directory and atomically rename within it, preserving the input
type. Files renamed into it from elsewhere retain their old label and require
an explicit producer-side label repair. Confined external producers need
their own reviewed write permission; ordinary workload containers receive no
new ability to write discovery inputs. Recreating the entire directory also
requires host-side `restorecon` before relying on its contents.

For a target-label audit, retain the types of representative basic discovery
paths before applying the worker overlay:

```bash
sudo ls -LdZ /sys /sys/bus/pci/devices /sys/devices/system/cpu \
  /sys/devices/system/cpu/online /sys/devices/virtual/dmi/id \
  /proc/sys /proc/sys/kernel /proc/sys/kernel/osrelease /proc/modules \
  /proc/swaps "/usr/lib/modules/$(uname -r)" \
  "/usr/lib/modules/$(uname -r)/modules.builtin" \
  "/boot/config-$(uname -r)"
```

## Update the existing Kustomize deployment

Inspect the rendered deployment and then apply it:

```bash
kubectl kustomize deployment/overlays/selinux \
  > "$HOME/nfd-selinux-results/rendered.yaml"
kubectl apply -k deployment/overlays/selinux
kubectl -n node-feature-discovery rollout status \
  daemonset/nfd-worker --timeout=300s
kubectl -n node-feature-discovery get pods -o wide
kubectl -n node-feature-discovery logs daemonset/nfd-worker --since=3m
```

This reuses the existing objects and image. Readiness alone does not prove
every discovery source is working. Verify the effective process security and
both formerly denied source paths.

```bash
sudo ps -eo label,pid,uid,comm | grep '[n]fd-worker'
```

Expected: `system_u:system_r:nfd_worker_t:s0`, UID 65534. Inspect the PID shown
above to confirm the kernel context and capability sets:

```bash
# Replace 12345 with the worker PID from ps.
sudo cat /proc/12345/attr/current
sudo grep -E '^(Uid|Gid|Cap|NoNewPrivs|Seccomp)' /proc/12345/status
```

All capability sets should be zero and `NoNewPrivs` should be 1. Do not infer
the effective domain solely from the Kubernetes securityContext request.

## Test module discovery and a real local input

`kernel.enabledmodule` is published only when reading `modules.builtin`
succeeds. Check it in the worker's NodeFeature object:

```bash
kubectl -n node-feature-discovery get nodefeature 2u2g-emr-0442 \
  -o go-template='{{with index .spec.features.flags "kernel.enabledmodule"}}enabled modules: {{len .elements}}{{else}}MISSING kernel.enabledmodule{{end}}{{"\n"}}'
```

Create a temporary host-side local input. A nonzero capability count or a
label mismatch should be investigated before treating the deployment as
verified.

```bash
printf 'feature.node.kubernetes.io/selinux-read-test=true\n' | \
  sudo tee /etc/kubernetes/node-feature-discovery/features.d/.selinux-read-test >/dev/null
sudo mv /etc/kubernetes/node-feature-discovery/features.d/.selinux-read-test \
  /etc/kubernetes/node-feature-discovery/features.d/selinux-read-test
sudo matchpathcon -V /etc/kubernetes/node-feature-discovery/features.d/selinux-read-test
kubectl wait --for=jsonpath='{.metadata.labels.feature\.node\.kubernetes\.io/selinux-read-test}'=true \
  node/2u2g-emr-0442 --timeout=180s
kubectl get node 2u2g-emr-0442 \
  -L feature.node.kubernetes.io/selinux-read-test \
  -L feature.node.kubernetes.io/pci-0302_10de.present
sudo ausearch -m AVC,USER_AVC -ts recent \
  -se system_u:system_r:nfd_worker_t:s0 -i
```

Expected: a positive enabled-module count, `selinux-read-test=true`, the
existing NVIDIA PCI label, and no new NFD-domain AVCs. Test the input watcher
by atomically changing the test file to `...=updated` and waiting for the
label's value to change. Keep the results and any denials; do not blindly
generate policy from all audit events.

Remove the fixture after the test:

```bash
sudo rm /etc/kubernetes/node-feature-discovery/features.d/selinux-read-test
```

If worker startup fails, collect its pod description and the domain-filtered
AVCs instead of retrying for several minutes. A successful policy load proves
linking only; target execution and all desired sources remain runtime tests.

## Helm-managed NFD

The chart already supports `worker.securityContext`. Add
`-f deployment/selinux/worker-values.yaml` to the existing release's reviewed
values after installing the host policy and labeling the exact subtree. This
does not require an NFD binary rebuild. Do not create a second NFD installation
on a cluster already managed through Kustomize.

## Rollback

Restore the original worker context and wait for the rollout before removing
the domain from the host policy:

```bash
kubectl apply -k deployment/overlays/default
kubectl -n node-feature-discovery rollout status \
  daemonset/nfd-worker --timeout=300s
sudo semodule -r nfd-worker
sudo restorecon -RFv /etc/kubernetes/node-feature-discovery/features.d
```

Confirm no `nfd_worker_t` processes remain before removing the module. Removing
the module does not relabel files automatically. Rollback restores the old
deployment and its original read-denial limitations.
