# SELinux: worker remains Ready while module metadata and local-feature discovery are denied

This is **not being reported as a P0 for this deployment**: the worker starts and publishes some features, including NVIDIA PCI presence. However, incomplete discovery under SELinux enforcing may need to be addressed for full adoption on these systems. Pod readiness alone does not establish that the configured discovery sources are working.

## What happened

With NFD v0.20.1 deployed through its default Kustomize overlay on AlmaLinux 10.3, the worker ran as the ordinary `container_t` domain, UID 65534, with SELinux enforcing. It repeatedly received these two host-access denials:

- Reading `modules.builtin`, labeled `modules_dep_t`.
- Reading `/etc/kubernetes/node-feature-discovery/features.d`, labeled `kubernetes_file_t`.

Relevant observed AVC records:

```text
avc: denied { read } for pid=6006 comm=nfd-worker name=modules.builtin dev="nvme0n1p2" ino=17329975 scontext=system_u:system_r:container_t:s0:c280,c954 tcontext=system_u:object_r:modules_dep_t:s0 tclass=file permissive=0

avc: denied { read } for pid=6006 comm=nfd-worker name=features.d dev="nvme0n1p2" ino=4731175120 scontext=system_u:system_r:container_t:s0:c280,c954 tcontext=system_u:object_r:kubernetes_file_t:s0 tclass=dir permissive=0
```

These are permissions failures on existing host inputs, rather than an absent modules file or a missing volume mount. The default deployment already mounts the relevant paths read-only; that does not authorize access through SELinux.

The impact differs by source:

- In v0.20.1, failure to read built-in module metadata prevents publication of `kernel.enabledmodule`, even if loaded modules were discovered successfully. This follows the [source's publication logic](https://github.com/kubernetes-sigs/node-feature-discovery/blob/v0.20.1/source/kernel/kernel.go#L141-L155). Rules depending on that feature can therefore miss modules that exist on the node.
- The local source cannot read its feature-input directory. Labels/features supplied through that directory cannot be discovered reliably while access is denied.

The NVIDIA PCI-presence label continued to be published, so the failure is partial rather than a complete loss of worker functionality.

## Expected behavior

The supported deployment on an enforcing SELinux host should have the policy and file labels needed to read its configured discovery inputs while retaining non-root, non-privileged operation. The host-policy prerequisites, domain selection, and installation/labeling steps should be explicit.

The fix should preserve read-only host access and workload confinement. Broad access to unrelated Kubernetes configuration or host-device administration is unnecessary for these two reads.

## Environment

- NFD: v0.20.1, default Kustomize deployment.
- OS: AlmaLinux 10.3.
- Kernel: `6.12.0-264.16.1.el10_3.x86_64`.
- Kubernetes: v1.37.2.
- Runtime: containerd 2.4.2.
- SELinux: Enforcing, targeted policy.
- `container-selinux-2.250.0-1.el10.noarch`.
- `selinux-policy-42.1.27-2.el10_3.2.noarch`.
- `selinux-policy-targeted-42.1.27-2.el10_3.2.noarch`.
- Hardware included an NVIDIA RTX PRO 6000 Blackwell Server Edition (GB202). The denied paths are general NFD inputs, not GPU-specific controls.

## Reproduction

On a comparable enforcing SELinux node with the host inputs present and their distribution labels intact:

```bash
getenforce
rpm -q container-selinux selinux-policy selinux-policy-targeted

kubectl apply -k \
  'https://github.com/kubernetes-sigs/node-feature-discovery/deployment/overlays/default?ref=v0.20.1'

kubectl -n node-feature-discovery rollout status \
  daemonset/nfd-worker --timeout=180s

sudo ls -lZ "/usr/lib/modules/$(uname -r)/modules.builtin"
sudo ls -ldZ /etc/kubernetes/node-feature-discovery/features.d

sudo ps -eo label,pid,uid,comm | grep '[n]fd-worker'
sudo ausearch -m AVC,USER_AVC -ts recent -c nfd-worker -i
```

Check source results and local-input behavior as well as readiness. In particular, inspect `.spec.features.flags["kernel.enabledmodule"]` in the affected worker's NodeFeature object and whether a plaintext input in `features.d` produces its expected label. A missing or incorrectly mounted input is a separate problem and should be ruled out first.

## Existing reports checked

Checked on **2026-11-21**. Searches of NFD issues for SELinux, `modules.builtin`, and local-input permission denials did not identify an open issue covering these two enforcing-policy failures. Related work:

- [NFD #2155: worker CrashLoopBackoff with SELinux enabled](https://github.com/kubernetes-sigs/node-feature-discovery/issues/2155) is **closed**. Its report describes an API connection timeout with SELinux permissive, and the maintainer identified cluster/API connectivity as the apparent problem. It is not evidence that these read denials have been addressed.
- [NFD PR #2636: publish loaded modules when modules.builtin cannot be read](https://github.com/kubernetes-sigs/node-feature-discovery/pull/2636) is **open**. It addresses the missing-`enabledmodule` consequence by allowing partial results. It does not authorize the metadata read or resolve access to `features.d`.
- [NFD #1855](https://github.com/kubernetes-sigs/node-feature-discovery/issues/1855) is **closed** and concerns unavailable kernel inputs in a development deployment. It provides related source-discovery context rather than an enforcing SELinux policy fix.

These statuses should be rechecked before filing.

## Where the SELinux policy belongs

I could not find a dedicated NFD SELinux policy in the inspected upstream NFD source or a dedicated NFD domain in the inspected upstream `container-selinux` policy. NFD's `source/kernel/selinux.go` detects the host's SELinux state; it is not an access-control policy for the worker.

The relevant existing policy is split between projects:

- **`containers/container-selinux`** supplies container domains and Kubernetes-container integration. Its [container.te](https://github.com/containers/container-selinux/blob/v2.250.0/container.te) defines `container_t` through its domain machinery and defines `kubernetes_file_t`; its [container.fc](https://github.com/containers/container-selinux/blob/v2.250.0/container.fc) labels `/etc/kubernetes(/.*)?` as `kubernetes_file_t`. That explains the local-input label observed here.
- **The distribution's `selinux-policy` packages** supply kernel/module policy. The upstream host-policy [modutils.fc](https://github.com/fedora-selinux/selinux-policy/blob/9d23da6917bb69fc423ab5771c42aed0a13b9e71/policy/modules/system/modutils.fc) assigns `modules_dep_t` to module metadata, and [modutils.if](https://github.com/fedora-selinux/selinux-policy/blob/9d23da6917bb69fc423ab5771c42aed0a13b9e71/policy/modules/system/modutils.if) provides interfaces for reading it. Those references explain the policy structure; they are not a claim that the upstream revision exactly matches AlmaLinux's packaged policy.

This suggests coordination between NFD and the container/host-policy maintainers. NFD is the appropriate place to describe the broken discovery behavior and agree on the supported deployment contract. A reusable container domain or permission change may belong in `container-selinux`, while host-policy packaging and labels remain distribution concerns. The final ownership of an NFD-specific policy needs maintainer agreement.

The existing `container_device_t` and device-plugin domains in `container-selinux` are not evidence of an NFD policy: they authorize device access, and the plugin variants include additional kubelet/sysfs access. They should not be selected merely to make these read denials disappear.

## Validation of an experimental confined configuration

The complete CIL below was tested on the system above without changing the NFD binary. Only the worker's deployment security context and the host policy/local-input labels were changed; master and GC were left unchanged.

The experimental configuration used:

- A dedicated `nfd_worker_t:s0` domain, retaining `mcs_constrained_type`.
- `privileged: false`, UID 65534, all Linux capability sets zero, `NoNewPrivs: 1`, and RuntimeDefault seccomp (`Seccomp: 2` observed).
- Read-only root filesystem and host mounts.
- Existing distribution labels for kernel module metadata.
- A dedicated `nfd_local_feature_t` label only for the exact `features.d` subtree, with read/watch access for the worker.

The following passed:

- Worker rollout, effective kernel process-context verification, discovery completion, and NodeFeature publication.
- Publication of **477 enabled modules** before reboot and **476 after reboot**. The count includes runtime-loaded modules and is not expected to remain constant across boots.
- Creation, update, and removal of a real host-side local input, with the corresponding node label appearing, changing, and disappearing. Updates triggered discovery between periodic scans.
- Retention of the NVIDIA PCI-presence label.
- Policy queries against the node's actual compiled policy and installed file contexts: required reads were present; generic Kubernetes-state reads, unrelated host-file writes, module loading, and ordinary-container access to the new input type remained denied.
- Reboot persistence of policy availability, expected input-directory labeling, effective worker confinement, and module discovery.
- No matching `nfd_worker_t` AVCs during the successful functional runs or since reboot.

The experimental domain names are not existing upstream NFD interfaces. The CIL is a tested starting point for review, not a claim of a portable minimal policy. It inherits the host's container-policy attributes, so aggregate permissions must be checked on each supported platform.

Deploying this experiment requires installing the host policy and labeling the exact input subtree before selecting the new worker domain; changing only `seLinuxOptions` is insufficient. Confined host processes that produce local inputs may need their own reviewed write access to the new input type. Rollback, other platforms, topology-updater, and optional/alternate source configurations were not validated.

## Tested CIL

```lisp
; SPDX-License-Identifier: Apache-2.0
; Opt-in policy for the non-root, read-only NFD worker on SELinux hosts.
; Load on every selected worker node before assigning nfd_worker_t to pods.
(type nfd_worker_t)
(roletype system_r nfd_worker_t)
(typeattributeset domain (nfd_worker_t))
(typeattributeset container_domain (nfd_worker_t))
(typeattributeset container_net_domain (nfd_worker_t))
(typeattributeset process_user_target (nfd_worker_t))
(typeattributeset mcs_constrained_type (nfd_worker_t))

; Executables and projected configuration/credentials in the container image.
; The target EL10 policy does not give every container_domain file:map.
(allow nfd_worker_t container_file_t (dir (getattr search open read)))
(allow nfd_worker_t container_file_t (lnk_file (getattr read)))
(allow nfd_worker_t container_file_t
    (file (getattr open read execute execute_no_trans entrypoint map)))
(allow nfd_worker_t container_ro_file_t (dir (getattr search open read)))
(allow nfd_worker_t container_ro_file_t (lnk_file (getattr read)))
(allow nfd_worker_t container_ro_file_t
    (file (getattr open read execute execute_no_trans entrypoint map)))

; getBuiltinModules reads modules.builtin through the existing read-only
; /host-lib mount. Keep distribution labels on all kernel module metadata.
(allow nfd_worker_t modules_dep_t (file (getattr open read)))
(allow nfd_worker_t modules_dep_t (dir (getattr search open read)))

; Hardware discovery reads PCI, CPU topology/power, DMI, NUMA, hugepages and
; storage attributes through /host-sys. Spell these reads out instead of
; relying on a distribution's container_domain attribute to supply them.
(allow nfd_worker_t sysfs_t (dir (getattr search open read)))
(allow nfd_worker_t sysfs_t (file (getattr open read)))
(allow nfd_worker_t sysfs_t (lnk_file (getattr read)))
(allow nfd_worker_t cpu_online_t (file (getattr open read)))

; Kernel version comes from /proc/sys/kernel/osrelease. CPU information,
; loaded modules and swap discovery use procfs and module-object labels.
(allow nfd_worker_t proc_t (dir (getattr search open read)))
(allow nfd_worker_t proc_t (lnk_file (getattr read)))
(allow nfd_worker_t sysctl_t (dir (getattr search)))
(allow nfd_worker_t sysctl_kernel_t (dir (getattr search)))
(allow nfd_worker_t sysctl_kernel_t (file (getattr open read)))
(allow nfd_worker_t modules_object_t (dir (getattr search open read)))
(allow nfd_worker_t modules_object_t (file (getattr open read)))
(allow nfd_worker_t modules_object_t (lnk_file (getattr read)))

; The kernel.selinux source reads /host-sys/fs/selinux/enforce. Read access
; to selinuxfs does not authorize the security:setenforce operation.
(allow nfd_worker_t security_t (dir (getattr search open read)))
(allow nfd_worker_t security_t (file (getattr open read)))
(allow nfd_worker_t security_t (lnk_file (getattr read)))

; Go's runtime can inspect its own cgroup CPU quota while initializing.
(allow nfd_worker_t cgroup_t (dir (getattr search open read)))
(allow nfd_worker_t cgroup_t (file (getattr open read)))
(allow nfd_worker_t cgroup_t (lnk_file (getattr read)))

; Retain read-only host discovery used by the default mounts. These grants
; neither permit executing host files nor loading modules or changing sysfs.
(allow nfd_worker_t boot_t (dir (getattr search open read)))
(allow nfd_worker_t boot_t (file (getattr open read)))
(allow nfd_worker_t boot_t (lnk_file (getattr read)))
(allow nfd_worker_t etc_t (file (getattr open read)))
(allow nfd_worker_t etc_t (lnk_file (getattr read)))
(allow nfd_worker_t lib_t (dir (getattr search open read)))
(allow nfd_worker_t lib_t (file (getattr open read)))
(allow nfd_worker_t lib_t (lnk_file (getattr read)))
(allow nfd_worker_t proc_t (file (getattr open read)))

; features.d is a host producer -> worker input. Do not grant the worker read
; access to kubernetes_file_t, which also covers unrelated Kubernetes state.
(type nfd_local_feature_t)
(roletype object_r nfd_local_feature_t)
(typeattributeset file_type (nfd_local_feature_t))
(filecon "/etc/kubernetes/node-feature-discovery/features\.d(/.*)?" any
    (system_u object_r nfd_local_feature_t ((s0) (s0))))
(allow nfd_worker_t nfd_local_feature_t (dir (getattr search open read watch)))
(allow nfd_worker_t nfd_local_feature_t (file (getattr open read)))
(allow nfd_worker_t nfd_local_feature_t (lnk_file (getattr read)))
```
