#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
build="$here/../work/nvdriver-offscreen"
mode=${1:-}
case "$mode" in
    stock|nvdriver) ;;
    *) echo "Usage: bash $0 stock|nvdriver" >&2; exit 2 ;;
esac
log=$(mktemp --suffix=.log "$here/vulkan-$mode-XXXXXXXX")
printf 'Log: %s\n' "$log"
exec > >(tee -a "$log") 2>&1
probe=("$build/probe" "$build/vert.spv" "$build/frag.spv")
icd=/usr/share/vulkan/icd.d/nvidia_icd.json
if [[ "$mode" == stock ]]; then
    exec timeout 60s env VK_DRIVER_FILES="$icd" "${probe[@]}"
fi
for bdf in 0000:04:00.0 0000:09:00.0; do
    [[ "$(basename "$(readlink "/sys/bus/pci/devices/$bdf/driver")")" == nvidia_rs ]] ||
        { echo "Expected nvdriver on $bdf" >&2; exit 1; }
done
sudo -v
launcher=(sudo timeout 60s python3 /usr/local/lib/nvdriver-lts/rmapi_namespace_launcher.py
    --gpu-node 0=/dev/nvidia-rs-rmapi-gpu0 --gpu-node 1=/dev/nvidia-rs-rmapi-gpu1
    --bdf 0=0000:04:00.0 --bdf 1=0000:09:00.0)
"${launcher[@]}" -- env VK_DRIVER_FILES="$icd" LD_PRELOAD="$build/rmapi-trace.so" "${probe[@]}"
