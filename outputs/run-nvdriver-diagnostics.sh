#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if (( $# == 1 )); then
    case "$1" in
        graphics) exec python3 -I "$here/install-nvdriver-graphics.py" ;;
        scrub)
            scrub_log=$(mktemp --suffix=.log "$here/scrub-XXXXXXXX")
            ln -sfnT -- "${scrub_log##*/}" "$here/scrub-latest.log"
            sudo btrfs scrub start -B -r -d /home 2>&1 | python3 "$here/nvdiag-log.py" "$scrub_log"
            exit
            ;;
        disk)
            disk_log=$(mktemp --suffix=.log "$here/disk-XXXXXXXX")
            ln -sfnT -- "${disk_log##*/}" "$here/disk-latest.log"
            (
                sudo -v || exit 1
                printf 'SMART /dev/sdb\n'
                rc=0
                sudo smartctl -x /dev/sdb || rc=$?
                printf 'smartctl exit=%d\n' "$rc"
                printf 'Btrfs device stats\n'
                sudo btrfs device stats /home
                printf 'Btrfs scrub status\n'
                sudo btrfs scrub status /home
            ) 2>&1 | python3 "$here/nvdiag-log.py" "$disk_log"
            exit
            ;;
        install|rollback)
            action_log=$(mktemp --suffix=.log "$here/nvdiag-module-XXXXXXXX")
            ln -sfnT -- "${action_log##*/}" "$here/nvdiag-module-latest.log"
            (
                printf 'Действие %s, ядро %s\n' "$1" "$(uname -r)"
                bash "$here/update-nvdriver-lts-module.sh" "$1" || {
                    rc=$?
                    printf 'Установка или откат не завершились (код %d). Перезагрузка не нужна.\n' "$rc"
                    exit "$rc"
                }
                sha256sum /usr/local/lib/nvdriver-lts/nvidia_rs.ko
            ) 2>&1 | python3 "$here/nvdiag-log.py" "$action_log"
            exit
            ;;
    esac
fi
if (( $# )); then
    printf 'Использование: nvdiag [graphics|install|rollback|disk|scrub]\n' >&2
    exit 2
fi

log=$(mktemp --suffix=.log "$here/nvdiag-XXXXXXXX")
latest="$here/nvdiag-latest.log"
ln -sfnT -- "${log##*/}" "$latest"
printf 'Последний общий журнал: %s\n' "$latest"
run_diagnostics() {
    local gpu target driver mode
    local compute_rc=0 vulkan_rc=0 display_rc=0 media_rc=0 uvm_rc=0
    local -a drivers=() trace=()
    printf 'Ядро: %s\n' "$(uname -r)"
    for gpu in 0000:04:00.0 0000:09:00.0; do
        if target=$(readlink "/sys/bus/pci/devices/$gpu/driver"); then
            driver=${target##*/}
        else
            driver=unbound
        fi
        drivers+=("$driver")
        printf 'GPU %s: %s\n' "$gpu" "$driver"
    done

    case "${drivers[*]}" in
        'nvidia nvidia') mode=stock ;;
        'nvidia_rs nvidia_rs') mode=nvdriver; trace=(--trace) ;;
        *)
            printf 'Для прогона обе карты должны быть привязаны к одному драйверу NVIDIA или nvdriver.\n' >&2
            return 1
            ;;
    esac
    ln -sfnT -- "${log##*/}" "$here/nvdiag-$mode-latest.log" || return

    if [[ "$mode" == nvdriver ]]; then
        local source="$here/nvdriver-rmapi-trace.c"
        local tracer="$here/../work/nvdriver-offscreen/rmapi-trace.so"
        if [[ "$source" -nt "$tracer" ]] || ! readelf -h "$tracer" >/dev/null 2>&1; then
            local candidate
            candidate=$(mktemp "${tracer}.XXXXXXXX") || return 1
            if ! gcc -std=c11 -Wall -Wextra -Werror -O2 -shared -fPIC "$source" -ldl -o "$candidate" ||
                ! readelf -h "$candidate" >/dev/null ||
                ! mv -fT -- "$candidate" "$tracer"; then
                rm -f -- "$candidate"
                printf 'Не удалось подготовить трассировщик RMAPI.\n' >&2
                return 1
            fi
        fi
    fi

    if [[ "$mode" == nvdriver ]]; then
        if grep -qw nvdriver_graphics=1 /proc/cmdline; then
            sha256sum /usr/local/lib/nvdriver-lts-graphics/nvidia_rs.ko
            journalctl -b -u nvdriver-graphics.service --no-pager -n 80 || true
            journalctl -k -b --no-pager -o cat --grep='NVKMS callback-ex|nvidia_rs_modeset_bridge: op\(.*status=0x[1-9a-f]' || true
        else
            sha256sum /usr/local/lib/nvdriver-lts/nvidia_rs.ko
        fi
    fi
    printf '\n=== DRM/KMS, EGL/GBM, OpenGL и KDE (%s) ===\n' "$mode"
    bash "$here/check-nvdriver-display.sh" || display_rc=$?
    printf '\n=== CUDA и P2P (%s) ===\n' "$mode"
    bash "$here/run-nvdriver-compute.sh" "$mode" "${trace[@]}" || compute_rc=$?
    printf '\n=== Vulkan offscreen (%s) ===\n' "$mode"
    bash "$here/run-nvdriver-vulkan.sh" "$mode" || vulkan_rc=$?
    local -a media_launcher=(timeout 30s)
    if [[ $mode == nvdriver ]]; then
        media_launcher=(sudo timeout 30s python3 /usr/local/lib/nvdriver-lts/rmapi_namespace_launcher.py
            --gpu-node 0=/dev/nvidia-rs-rmapi-gpu0 --gpu-node 1=/dev/nvidia-rs-rmapi-gpu1
            --bdf 0=0000:04:00.0 --bdf 1=0000:09:00.0 --)
    fi
    "${media_launcher[@]}" bash "$here/check-nvdriver-media.sh" || media_rc=$?
    for gpu in 0000:04:00.0 0000:09:00.0; do
        printf 'UVM managed page GPU %s\n' "$gpu"
        "${media_launcher[@]}" python3 "$here/check-nvdriver-uvm.py" "$gpu" || uvm_rc=$?
    done
    printf '\nКоды завершения: CUDA/P2P=%s, Vulkan=%s, Display=%s, NVENC/NVDEC=%s, UVM=%s\n' "$compute_rc" "$vulkan_rc" "$display_rc" "$media_rc" "$uvm_rc"
    if (( compute_rc != 0 )); then return "$compute_rc"; fi
    if (( vulkan_rc != 0 )); then return "$vulkan_rc"; fi
    if (( media_rc != 0 )); then return "$media_rc"; fi
    if (( uvm_rc != 0 )); then return "$uvm_rc"; fi
    return "$display_rc"
}

run_diagnostics 2>&1 | python3 "$here/nvdiag-log.py" "$log"
