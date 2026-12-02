#!/usr/bin/env bash
set -euo pipefail

stage="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../work/nvdriver-lts-stage" && pwd)"
if [[ "$(uname -r)" != 6.18.65-1-cachyos-lts ]]; then
    echo 'Для пробного запуска сначала нужна загрузка linux-cachyos-lts 6.18.65-1.' >&2
    exit 1
fi
if [[ -d /sys/module/nvidia || -d /sys/module/nouveau || -d /sys/module/nvidia_rs ]]; then
    echo 'Драйвер GPU уже загружен. Пробная загрузка остановлена.' >&2
    exit 1
fi
if systemctl is-active --quiet display-manager.service; then
    echo 'Графическая сессия активна. Пробная загрузка остановлена.' >&2
    exit 1
fi
cd -- "$stage"
sha256sum -c SHA256SUMS
for firmware in nvidia-rs/580.178.04/gv100.fw nvidia/580.178.04/gsp_ga10x.bin; do
    cmp -- "firmware/$firmware" "/usr/lib/firmware/$firmware"
done
for gpu in 0000:04:00.0 0000:09:00.0; do
    [[ -d "/sys/bus/pci/devices/$gpu" ]]
    if [[ -L "/sys/bus/pci/devices/$gpu/driver" ]]; then
        printf 'У %s уже есть драйвер. Пробная загрузка остановлена.\n' "$gpu" >&2
        exit 1
    fi
done

sudo insmod modules/nvidia_rs.ko \
    pci_target=0000:04:00.0,0000:09:00.0 runtime_engines=1 \
    driver_version=580.196.07 gsp_abi=580 v100_hbm_ndiv=0 v100_p0_gpc_ndiv=0
for gpu in 0000:04:00.0 0000:09:00.0; do
    [[ "$(basename "$(readlink "/sys/bus/pci/devices/$gpu/driver")")" == nvidia_rs ]]
done
sudo timeout 30s python3 tools/rmapi_namespace_launcher.py \
    --gpu-node 0=/dev/nvidia-rs-rmapi-gpu0 --gpu-node 1=/dev/nvidia-rs-rmapi-gpu1 \
    --bdf 0=0000:04:00.0 --bdf 1=0000:09:00.0 -- nvidia-smi -L
exec bash "$stage/../../outputs/run-nvdriver-compute.sh" nvdriver
