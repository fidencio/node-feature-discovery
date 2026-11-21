#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Query an offline linked policy; never load policy into the running kernel.
set -euo pipefail
policy=${1:?usage: test-policy.sh POLICY FILE_CONTEXTS}
contexts=${2:?usage: test-policy.sh POLICY FILE_CONTEXTS}

permission() {
    local source=$1 target=$2 class=$3 perm=$4 expected=$5 result
    result=$(sesearch --allow -s "$source" -t "$target" -c "$class" -p "$perm" "$policy")
    if [[ "$expected" == yes ]]; then
        [[ -n "$result" ]] || { echo "Missing $source $target $class:$perm" >&2; exit 1; }
    else
        [[ -z "$result" ]] || { echo "Unexpected $result" >&2; exit 1; }
    fi
}

for perm in read open map execute execute_no_trans entrypoint; do
    permission nfd_worker_t container_file_t file "$perm" yes
done
permission nfd_worker_t modules_dep_t file read yes
for target in sysfs_t proc_t modules_object_t cgroup_t; do
    for perm in getattr open read; do
        permission nfd_worker_t "$target" file "$perm" yes
    done
    for perm in getattr search open read; do
        permission nfd_worker_t "$target" dir "$perm" yes
    done
    permission nfd_worker_t "$target" lnk_file read yes
done
permission nfd_worker_t cpu_online_t file read yes
permission nfd_worker_t sysctl_t dir search yes
permission nfd_worker_t sysctl_kernel_t dir search yes
permission nfd_worker_t sysctl_kernel_t file read yes
permission nfd_worker_t security_t file read yes
permission nfd_worker_t security_t file write no
permission nfd_worker_t security_t security setenforce no
permission nfd_worker_t nfd_local_feature_t file read yes
permission nfd_worker_t nfd_local_feature_t dir watch yes
for target in modules_dep_t modules_object_t nfd_local_feature_t sysfs_t \
    cpu_online_t sysctl_kernel_t security_t boot_t lib_t proc_t etc_t; do
    for perm in write create unlink; do
        permission nfd_worker_t "$target" file "$perm" no
    done
done
if seinfo -tkubernetes_file_t "$policy" | grep -qw kubernetes_file_t; then
    permission nfd_worker_t kubernetes_file_t file read no
    permission nfd_worker_t kubernetes_file_t dir read no
else
    echo 'SKIP: this offline base lacks kubernetes_file_t; check on the target host'
fi
permission nfd_worker_t shadow_t file read no
permission nfd_worker_t nfd_worker_t capability sys_module no
permission container_t modules_dep_t file read no
permission container_t nfd_local_feature_t file read no
permission container_t nfd_local_feature_t file write no

if seinfo -aunconfined_domain_type -x "$policy" | grep -qw nfd_worker_t; then
    echo 'NFD worker must remain confined' >&2
    exit 1
fi
if seinfo --permissive "$policy" | grep -qw nfd_worker_t; then
    echo 'NFD worker must remain enforcing' >&2
    exit 1
fi
for path in \
    /etc/kubernetes/node-feature-discovery/features.d \
    /etc/kubernetes/node-feature-discovery/features.d/test \
    /etc/kubernetes/node-feature-discovery/features.d/subdir/test; do
    actual=$(matchpathcon -N -n -f "$contexts" "$path")
    [[ "$actual" == system_u:object_r:nfd_local_feature_t:s0 ]]
done
for path in \
    /etc/kubernetes/admin.conf \
    /etc/kubernetes/node-feature-discovery/featuresXd/test \
    /usr/lib/modules/6.12.0-test/modules.builtin; do
    actual=$(matchpathcon -N -n -f "$contexts" "$path")
    [[ "$actual" != *:nfd_local_feature_t:* ]]
done
echo 'NFD policy permission and scoped file-context checks passed'
