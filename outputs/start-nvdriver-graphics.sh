#!/usr/bin/env bash
set -euo pipefail
release=6.18.65-1-cachyos-lts
[[ $(uname -r) == "$release" ]]
dir=/usr/local/lib/nvdriver-lts-graphics
cd "$dir"
sha256sum -c SHA256SUMS
for gpu in 0000:04:00.0 0000:09:00.0; do
    [[ ! -L /sys/bus/pci/devices/$gpu/driver ]]
done
insmod ./nvidia_rs.ko pci_target=0000:04:00.0,0000:09:00.0 runtime_engines=1 gsp_abi=580 \
    driver_version=580.196.07 v100_hbm_ndiv=0 v100_p0_gpc_ndiv=0
for gpu in 0000:04:00.0 0000:09:00.0; do
    [[ $(basename "$(readlink "/sys/bus/pci/devices/$gpu/driver")") == nvidia_rs ]]
done
# Capture offscreen results before DRM takes the boot console.
echo 'Проверка Vulkan на RTX до передачи консоли DRM'
log=$(mktemp /var/log/nvdriver-vulkan-XXXXXXXX.log)
echo "Журнал Vulkan: $log"
rc=0
timeout -k 3 45 python3 -I /usr/local/lib/nvdriver-lts/rmapi_namespace_launcher.py \
    --gpu-node 0=/dev/nvidia-rs-rmapi-gpu0 --gpu-node 1=/dev/nvidia-rs-rmapi-gpu1 \
    --bdf 0=0000:04:00.0 --bdf 1=0000:09:00.0 -- \
    env VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json LD_PRELOAD="$dir/rmapi-trace.so" \
    "$dir/vulkan-probe" "$dir/vert.spv" "$dir/frag.spv" > "$log" 2>&1 || rc=$?
sync -- "$log"
tail -n 4 "$log"
echo "Vulkan exit=$rc"
journalctl --sync
echo 'Инициализация NVKMS и DRM'
insmod ./nvidia_rs_uvm_bridge.ko
insmod ./nvidia_rs_modeset_bridge.ko debug_trace=1
modprobe video
modprobe drm_ttm_helper
# Load only display companions. Resolving their packaged dependencies with
# modprobe would also request the stock PCI driver.
insmod "$(modinfo -n nvidia_modeset)"
insmod "$(modinfo -n nvidia_drm)" modeset=1 fbdev=0
udevadm settle --timeout=12
shopt -s nullglob
for card in /sys/bus/pci/devices/0000:09:00.0/drm/card[0-9]*; do
    for state in /sys/class/drm/"${card##*/}"-*/status; do
        if [[ $(< "$state") == connected ]] && read -r _ < "${state%/status}/modes"; then
            ./kms-probe "/dev/dri/${card##*/}"
            for render in /sys/bus/pci/devices/0000:09:00.0/drm/renderD*; do
                timeout 15 ./gl-probe "/dev/dri/${render##*/}"
                systemctl start --no-block graphical.target
                exit
            done
        fi
    done
done
echo 'RTX 3070: нет готового DRM-выхода с режимами и render node.' >&2
exit 1
