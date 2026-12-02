#!/usr/bin/env bash
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
mode=${1:-}
case "$mode" in
    stock|nvdriver) ;;
    *) echo "Usage: bash $0 stock|nvdriver" >&2; exit 2 ;;
esac
log=$(mktemp --suffix=.log "$here/compute-$mode-XXXXXXXX")
printf 'Log: %s\n' "$log"
exec > >(tee -a "$log") 2>&1
unset CUDA_VISIBLE_DEVICES
test_environment=(env)
if [[ "${2:-}" == --trace ]]; then
    test_environment+=(LD_PRELOAD="$here/../work/nvdriver-offscreen/rmapi-trace.so")
fi
if [[ "$mode" == nvdriver ]]; then
    systemctl status nvdriver-lts.service --no-pager --lines=20 || true
fi
for gpu in 0000:04:00.0 0000:09:00.0; do
    lspci -nnk -s "$gpu"
done
if [[ "$mode" == nvdriver ]]; then
    launcher=(sudo timeout 90s python3 /usr/local/lib/nvdriver-lts/rmapi_namespace_launcher.py
        --gpu-node 0=/dev/nvidia-rs-rmapi-gpu0 --gpu-node 1=/dev/nvidia-rs-rmapi-gpu1
        --bdf 0=0000:04:00.0 --bdf 1=0000:09:00.0 --)
else
    launcher=(timeout 90s)
fi
exec "${launcher[@]}" "${test_environment[@]}" python3 "$here/check-nvdriver-compute.py" "$mode"
