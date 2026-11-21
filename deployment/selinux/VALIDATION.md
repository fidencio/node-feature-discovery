# Validation record

Source base: NFD v0.20.1, commit
`848df700cb6438122b0ede644b4ca6bf2ac4234f`.

Current status, 2026-11-21: validated on 2u2g-emr-0442, AlmaLinux 10.3 with
SELinux Enforcing. Worker startup/confinement, enabled-module publication,
local-input create/update/remove, target-policy permission/path checks, and
reboot persistence passed. No matching worker AVCs were reported in those
runs. This is an unpublished opt-in deployment/policy experiment, not a
claim of validation of every NFD source or platform. Rollback is documented
but has not been exercised.

Checked locally:

- Follow-up source audit made sysfs/proc/module-object/kernel-version,
  CPU-online, SELinux-status and cgroup reads explicit, retaining read-only
  permissions. This avoids relying on offline container_domain inheritance
  for basic discovery. Exact target labeling and successful source execution
  still require node checks.
- An additional never-loaded offline variant removes every source-attribute
  assignment for nfd_worker_t. Direct-source/direct-target queries still find
  the explicit file reads for image, sysfs/CPU-online, procfs/kernel-version,
  module metadata/objects, SELinux-status, cgroup, boot, os-release/library and
  local-feature types. This check isolates the supplied read baseline from
  distro-specific attribute inheritance; that variant is not deployed.

- `kubectl kustomize deployment/overlays/selinux` renders successfully.
- Comparing default and SELinux renders shows exactly one changed object:
  the `nfd-worker` DaemonSet. Existing master, GC, CRDs, RBAC, configuration,
  images, volumes and mounts are unchanged.
- Worker-only `nfd_worker_t:s0`, non-root operation, dropped capabilities,
  privileged=false, no privilege escalation, RuntimeDefault seccomp, read-only
  rootfs, read-only host mounts and no host PID/network namespace are checked.
- Helm rendering and lint pass with `worker-values.yaml`; master and GC keep
  their default contexts.
- CIL links into a disposable copy of the available Linux VM policy store.
  It was not loaded into the VM's running kernel.
- Offline queries check image read/execute/map, module metadata read,
  local-feature read/watch, denied input/module/sysfs/ordinary-etc writes,
  denied shadow read and module-load capability, no new ordinary-container
  local-input access, non-permissive/non-unconfined domain membership, and
  positive/negative scoped path matches.
- The offline base has no `kubernetes_file_t`. Its generic-Kubernetes-read
  denial assertions are explicitly skipped there and must run against the
  actual AlmaLinux host policy. This store is not claimed to match the target.
- Shell syntax and `git diff --check` pass.

There are no NFD binary changes, so no binary rebuild is required. No Go source
tests were run for this deployment/policy-only change.

Original target verification checklist (results follow):

- Policy linking against the node's exact installed policy.
- Actual process domain, UID, capabilities and no-new-privileges state.
- API connectivity, health checks and completion of all desired sources.
- Successful `kernel.enabledmodule` publication and a temporary local feature,
  including a watcher-driven update.
- Absence of new domain-specific AVCs, reboot persistence and rollback.

Target startup passed on AlmaLinux 10.3, 2026-11-21 at 15:36. The worker
rolled out successfully as v0.20.1, completed discovery, and updated its
NodeFeature object. The effective kernel process context was
system_u:system_r:nfd_worker_t:s0 with UID 65534, GID 0, all five capability
sets zero, NoNewPrivs=1 and Seccomp=2. SELinux was Enforcing and the
domain-filtered audit query returned no matches. Master and GC were not
restarted by the overlay. This validates startup and process confinement;
publication of enabled modules and local-input create/update/remove still
requires the functional tests below the deployment instructions.

Target functional create/update tests passed at 15:37: 477 enabled modules
were published, the local test file matched nfd_local_feature_t, and the node
label changed from true to updated while the NVIDIA PCI presence label stayed
true. Discovery ran at 15:37:57 and 15:37:58 between periodic scans, supporting
the file-change notification path. The domain-filtered audit query returned
no matches. The non-hidden staging filename selinux-read-test.tmp was briefly
read as a second input, producing harmless override messages; future tests
should stage to a hidden filename. Removal, target policy queries, reboot
persistence and rollback have not yet been validated.

The subsequent target removal and policy checks passed. Removing the local
input removed its node label. test-policy.sh passed against the host's
/var/lib/selinux/targeted/active/policy.kern and installed file contexts,
including the generic kubernetes_file_t read-denial checks skipped by the
offline base. Read/write boundaries, confinement attributes and scoped path
matches passed. The NVIDIA PCI presence label remained true and no new worker
AVCs matched. Runtime startup, module discovery, local create/update/remove,
and target policy checks are now validated. Reboot persistence and rollback
have not yet been exercised.

Reboot persistence passed at 15:46-15:47. SELinux remained Enforcing;
features.d matched its installed context; the restarted worker's effective
context was system_u:system_r:nfd_worker_t:s0, UID 65534/GID 0, all capability
sets zero, NoNewPrivs=1 and Seccomp=2. It published 476 enabled modules,
retained the NVIDIA PCI presence label, completed discovery after startup and
on its next periodic scan, and updated the NodeFeature object. The worker
subject audit query since boot returned no matches. The before/after module
counts are observations; enabled-module discovery includes runtime-loaded
modules and is not required to have a constant count across reboot.

Remaining untested areas: rollback, other platforms and optional/alternate
feature-source configurations. The two originally reported SELinux read
denials are resolved and their functional paths validated on this node.

Do not treat successful pod readiness or offline linking as proof of complete
hardware discovery. Follow the staged instructions in
`docs/deployment/selinux.md` and retain target audit events.
