#!/usr/bin/env bash

gpu_read_kfd_snapshot() {
  local script_dir
  script_dir=$(dirname -- "${BASH_SOURCE[0]}")
  if python3 -I -B -c 'import sys; sys.exit(sys.version_info < (3, 6))' >/dev/null 2>&1; then
    python3 -I -B "$script_dir/gpu-kfd-snapshot.py" "$1"
  else
    nix run --inputs-from "$script_dir/.." nixpkgs#python3 -- -I -B "$script_dir/gpu-kfd-snapshot.py" "$1"
  fi
}

gpu_snapshot_sysfs() {
  local root=$1 version='' targets
  local topology="$root/class/kfd/kfd/topology"
  local version_pattern='^[0-9]{3}\.[0-9]{2,3}(\.[0-9]{2,3})?$'

  unset NIX_GPU_NVIDIA_DRIVER_VERSION NIX_GPU_ROCM_TARGETS NIX_GPU_SYSFS_SNAPSHOT

  if { IFS= read -r version || [[ -n $version ]]; } 2>/dev/null < "$root/module/nvidia/version"; then
    if [[ $version =~ $version_pattern ]]; then
      export NIX_GPU_NVIDIA_DRIVER_VERSION=$version
    fi
  fi

  [[ -d $topology/nodes ]] || return 0
  if targets=$(gpu_read_kfd_snapshot "$topology"); then
    export NIX_GPU_SYSFS_SNAPSHOT=1
  fi
  if [[ -n $targets ]]; then
    export NIX_GPU_ROCM_TARGETS=$targets
  fi
  return 0
}

gpu_parse_cuda_capabilities() {
  local raw=$1 row='' capability capabilities=''
  local pattern='^[[:space:]]*([0-9]+\.[0-9]+)[[:space:]]*$'

  while IFS= read -r row || [[ -n $row ]]; do
    [[ $row =~ ^[[:space:]]*$ ]] && continue
    [[ $row =~ $pattern ]] || return 1
    capability=${BASH_REMATCH[1]}
    case ",$capabilities," in
      *",$capability,"*) ;;
      *) capabilities=${capabilities:+$capabilities,}$capability ;;
    esac
  done <<< "$raw"

  [[ -n $capabilities ]] || return 1
  printf '%s\n' "$capabilities"
}

gpu_probe_cuda() {
  local raw_capabilities capabilities
  unset NIX_GPU_CUDA_CAPABILITIES
  export NIX_GPU_CUDA_PROBE_STATUS=unavailable

  if command -v nvidia-smi >/dev/null 2>&1; then
    export NIX_GPU_CUDA_PROBE_STATUS=failed
    if raw_capabilities=$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader,nounits 2>/dev/null); then
      if capabilities=$(gpu_parse_cuda_capabilities "$raw_capabilities"); then
        export NIX_GPU_CUDA_CAPABILITIES=$capabilities
        export NIX_GPU_CUDA_PROBE_STATUS=ok
      fi
    fi
  fi
  return 0
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  set -euo pipefail
  gpu_snapshot_sysfs /sys
  gpu_probe_cuda
  exec "$@"
fi
