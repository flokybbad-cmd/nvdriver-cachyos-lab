#!/usr/bin/env bash
set -uo pipefail
here=$(dirname -- "$(realpath -- "$0")")
gpu=/sys/bus/pci/devices/0000:09:00.0
shopt -s nullglob
cards=("$gpu"/drm/card[0-9]*)
renders=("$gpu"/drm/renderD*)
kms=1
gl=1
if (( ${#cards[@]} )); then
    card=${cards[0]##*/}
    outputs=(/sys/class/drm/"$card"-*/status)
    for state in "${outputs[@]}"; do
        dir=${state%/status}
        read -r status < "$state"
        printf '%s %s modes=%s\n' "${dir##*/}" "$status" "$(wc -l < "$dir/modes")"
        if [[ $status == connected ]] && read -r _ < "$dir/modes"; then kms=0; fi
    done
    timeout 8 "$here/../work/nvdriver-offscreen/kms-probe" "/dev/dri/$card" || kms=1
else
    echo 'RTX 3070: ядро не зарегистрировало DRM card.'
fi
if (( ${#renders[@]} )); then
    timeout 12 "$here/../work/nvdriver-offscreen/gl-probe" "/dev/dri/${renders[0]##*/}" && gl=0
else
    echo 'RTX 3070: отсутствует DRM render node для GBM.'
fi
printf 'RTX 3070: KMS enumeration=%d, EGL/GBM/OpenGL=%d\n' "$kms" "$gl"
loginctl list-sessions --no-legend 2>/dev/null || :
pgrep -ax kwin_wayland || echo 'kwin_wayland не запущен'
(( kms == 0 && gl == 0 ))
