#!/usr/bin/env bash
set -euo pipefail

source "$1"

fail() {
  printf 'GPU probe: %s\n' "$1" >&2
  exit 1
}

root="$TMPDIR/gpu-sysfs"
mkdir -p "$root/module/nvidia"
printf '615.71.09' > "$root/module/nvidia/version"
export NIX_GPU_SYSFS_SNAPSHOT=1
gpu_snapshot_sysfs "$root"
[[ ${NIX_GPU_NVIDIA_DRIVER_VERSION-} == 615.71.09 ]] || fail 'driver without trailing newline'
bash -c '[[ ! -v NIX_GPU_SYSFS_SNAPSHOT ]]' || fail 'missing topology retained the old snapshot marker'
printf '580.126.20\n' > "$root/module/nvidia/version"
gpu_snapshot_sysfs "$root"
[[ ${NIX_GPU_NVIDIA_DRIVER_VERSION-} == 580.126.20 ]] || fail 'driver snapshot stayed stale'
printf 'invalid\n' > "$root/module/nvidia/version"
gpu_snapshot_sysfs "$root"
[[ -z ${NIX_GPU_NVIDIA_DRIVER_VERSION-} ]] || fail 'malformed driver retained'
printf '615.71.09\n' > "$root/module/nvidia/version"
gpu_snapshot_sysfs "$root"
rm "$root/module/nvidia/version"
gpu_snapshot_sysfs "$root"
[[ -z ${NIX_GPU_NVIDIA_DRIVER_VERSION-} ]] || fail 'missing driver retained'

topology="$root/class/kfd/kfd/topology"
nodes="$topology/nodes"
mkdir -p "$nodes"
printf '1\n' > "$topology/generation_id"
gpu_snapshot_sysfs "$root"
bash -c '[[ ! -v NIX_GPU_SYSFS_SNAPSHOT && ! -v NIX_GPU_ROCM_TARGETS ]]' || fail 'empty topology was marked usable'
rm "$topology/generation_id"
mkdir -p "$nodes/0"
printf '000\n' > "$nodes/0/gpu_id"
printf 'simd_count 0\ngfx_target_version 0\n' > "$nodes/0/properties"
gpu_snapshot_sysfs "$root"
bash -c '[[ ! -v NIX_GPU_SYSFS_SNAPSHOT ]]' || fail 'topology without a generation was marked usable'
printf '1\n' > "$topology/generation_id"
gpu_snapshot_sysfs "$root"
bash -c '[[ ${NIX_GPU_SYSFS_SNAPSHOT-} == 1 && ! -v NIX_GPU_ROCM_TARGETS ]]' || fail 'CPU-only topology was not exported'
for node in 1 2 3 4; do
  mkdir -p "$nodes/$node"
  printf '42\n' > "$nodes/$node/gpu_id"
done
printf 'gfx_target_version\t90010' > "$nodes/1/properties"
printf 'gfx_target_version 90010\n' > "$nodes/2/properties"
printf 'gfx_target_version 110000\n' > "$nodes/3/properties"
printf 'gfx_target_version 90010\n' > "$nodes/4/properties"
gpu_snapshot_sysfs "$root"
bash -c '[[ ${NIX_GPU_SYSFS_SNAPSHOT-} == 1 && ${NIX_GPU_ROCM_TARGETS-} == gfx90a,gfx1100 ]]' || fail 'usable topology, CPU filtering or target deduplication'
printf 'gfx_target_version 120001\n' > "$nodes/1/properties"
rm -r "$nodes/2" "$nodes/3"

check_incomplete_node() {
  gpu_snapshot_sysfs "$root"
  bash -c '[[ ! -v NIX_GPU_SYSFS_SNAPSHOT && ${NIX_GPU_ROCM_TARGETS-} == gfx1201 ]]' || fail "$1"
}

printf '0\n' > "$nodes/4/gpu_id"
printf 'simd_count 64\ngfx_target_version 0\n' > "$nodes/4/properties"
check_incomplete_node 'GPU without an assigned ID was ignored as a CPU'
printf 'gfx_target_version 0\n' > "$nodes/4/properties"
check_incomplete_node 'node with no SIMD count was ignored as a CPU'

rm "$nodes/4/gpu_id"
check_incomplete_node 'missing GPU ID was ignored or the usable target was lost'
printf 'invalid\n' > "$nodes/4/gpu_id"
check_incomplete_node 'invalid GPU ID was accepted'
printf '42\n' > "$nodes/4/gpu_id"

rm "$nodes/4/properties"
check_incomplete_node 'missing GPU properties were ignored'
for encoded in invalid 0 90016 901600 1000000000; do
  printf 'gfx_target_version %s\n' "$encoded" > "$nodes/4/properties"
  check_incomplete_node 'invalid GFX target was accepted'
done
rm "$nodes/1/properties" "$nodes/4/properties"
gpu_snapshot_sysfs "$root"
[[ -z ${NIX_GPU_ROCM_TARGETS-} ]] || fail 'removed topology retained'

check_python_fallback() (
  python=$(command -v python3)
  tools="$TMPDIR/gpu-probe-tools"
  mkdir -p "$tools"
  ln -s "$(command -v dirname)" "$tools/dirname"
  printf 'gfx_target_version 120001\n' > "$nodes/1/properties"
  printf 'gfx_target_version 90010\n' > "$nodes/4/properties"

  nix() {
    while [[ $# -gt 0 && $1 != -- ]]; do
      shift
    done
    shift || fail 'missing Python argument separator'
    "$python" "$@"
  }

  PATH="$tools" gpu_snapshot_sysfs "$root"
  bash -c '[[ ${NIX_GPU_SYSFS_SNAPSHOT-} == 1 && ${NIX_GPU_ROCM_TARGETS-} == gfx1201,gfx90a ]]' \
    || fail 'fallback without Python did not export the targets'
  printf '#!%s\nexit 127\n' "$BASH" > "$tools/python3"
  chmod +x "$tools/python3"
  PATH="$tools" gpu_snapshot_sysfs "$root"
  bash -c '[[ ${NIX_GPU_SYSFS_SNAPSHOT-} == 1 && ${NIX_GPU_ROCM_TARGETS-} == gfx1201,gfx90a ]]' \
    || fail 'fallback after a broken Python shim did not export the targets'

  # A fallback must not replace a failed capture with a later, healthy one.
  nix() {
    printf 'gfx90a,gfx1201\n'
  }
  printf '0\n' > "$nodes/4/gpu_id"
  printf 'simd_count 64\n' > "$nodes/4/properties"
  check_incomplete_node 'fallback retried an unusable capture'
)
check_python_fallback

capabilities=$(gpu_parse_cuda_capabilities $' 8.9 \n7.5\n\n8.9\n')
case $capabilities in
  8.9,7.5|7.5,8.9) ;;
  *) fail 'capability normalization or deduplication' ;;
esac
for raw in '' $'8.9\nN/A' $'8.9\ngarbage' '8.9,7.5'; do
  if gpu_parse_cuda_capabilities "$raw" >/dev/null; then
    fail 'empty or partially malformed query accepted'
  fi
done

probe_output=$'8.9\n 12.0 '
probe_exit=0
nvidia-smi() {
  printf '%s\n' "$probe_output"
  return "$probe_exit"
}
gpu_probe_cuda
[[ $NIX_GPU_CUDA_PROBE_STATUS == ok && ${NIX_GPU_CUDA_CAPABILITIES-} == 8.9,12.0 ]] || fail 'valid multi-GPU query rejected'
probe_output=$'8.9\nN/A'
gpu_probe_cuda
[[ $NIX_GPU_CUDA_PROBE_STATUS == failed && -z ${NIX_GPU_CUDA_CAPABILITIES-} ]] || fail 'malformed query kept stale capabilities'
probe_output=8.9
probe_exit=1
gpu_probe_cuda
[[ $NIX_GPU_CUDA_PROBE_STATUS == failed && -z ${NIX_GPU_CUDA_CAPABILITIES-} ]] || fail 'failed query accepted'
NIX_GPU_CUDA_PROBE_STATUS=ok
NIX_GPU_CUDA_CAPABILITIES=6.1
unset -f nvidia-smi
saved_path=$PATH
PATH="$TMPDIR/no-tools"
gpu_probe_cuda
PATH=$saved_path
[[ $NIX_GPU_CUDA_PROBE_STATUS == unavailable && -z ${NIX_GPU_CUDA_CAPABILITIES-} ]] || fail 'missing query tool retained capabilities'

printf 'GPU_PROBE_OK\n'
