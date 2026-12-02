#!/usr/bin/env bash
set -euo pipefail
mode=${1:-}
case "$mode" in install|rollback) ;; *) exit 2 ;; esac
base=/usr/local/lib/nvdriver-lts
dest="$base/nvidia_rs.ko"
backup="$base/nvidia_rs.before-heap-fix.ko"
candidate="$(dirname -- "$(realpath -- "$0")")/nvidia_rs-lts-display.ko"
old=f19161eed28953e64eefaccd0e1cc716d91c8314aa3aaff0ba7d23ac2ec4bfcc
new=0528b325cd4db824e55b03ce867fd497cc4752c6a202fc53427b66cc1d65f2c4
fb=363112575a4d47b15e46a510ed60cbc8d00dbd00b428470eae8f90fd5549bbf3
bus=6e03ce6376d67e8c6b107e4da6b90527a0e90ee0816fc739c8c5c20684d42e8d
fifo=33d63fb84c884fbb9e8e3c77cadb9cbd8dc4c93ced31afc2f1a0ceb6be276257
bar1=9d2aeb5f0fd0cb2794af8f065e2317fdd71ff8fc52f377a3f1ed8cab36737ff1
combined=1756bb8cbca5e2b88d1b7eaf2f82811b55536b0fc561bf41521f8b97da9730a0
va=56930c1d027ce8ead5767d927ae5b1ce51ecb1cd4e73cede190abf077d659e2b
heap=0dfe5d428036ff690509882bc99801dbe94a5707829057affbd60925ababa507
hash() { sha256sum -- "$1" | cut -d' ' -f1; }
verify() {
    [[ -f "$1" && ! -L "$1" && "$(hash "$1")" == "$2" &&
        "$(modinfo -F name "$1")" == nvidia_rs &&
        "$(modinfo -F vermagic "$1")" == '6.18.65-1-cachyos-lts '* ]]
}
if (( EUID != 0 )); then exec sudo -- bash "$0" "$mode"; fi
# Serialize against other invocations without creating a system lock file.
exec 9<"$base"
flock -x 9
[[ ! -e /sys/module/nvidia_rs ]] || { echo 'Выберите основной CachyOS для замены модуля.' >&2; exit 1; }
case "$mode" in
    install) source="$candidate"; expected=$new; previous=$old ;;
    rollback) if verify "$dest" "$new" || verify "$dest" "$bar1" || verify "$dest" "$fifo" || verify "$dest" "$bus" || verify "$dest" "$fb"; then
                  source="$(dirname -- "$candidate")/nvidia_rs-lts-bar1.ko"; expected=$bar1; previous=$new
              else source="$backup"; expected=$old; previous=$new; fi ;;
esac
if verify "$dest" "$expected"; then
    if [[ "$mode" == install ]]; then verify "$backup" "$old"; fi
    echo 'Выбранная версия уже установлена.'; exit 0
fi
{ verify "$dest" "$previous" || verify "$dest" "$heap" || verify "$dest" "$va" || verify "$dest" "$combined" || verify "$dest" "$bar1" || verify "$dest" "$fifo" || verify "$dest" "$bus" || verify "$dest" "$fb"; } && verify "$source" "$expected" ||
    { echo 'Хэш или ABI не совпал. Установка остановлена.' >&2; exit 1; }
if [[ "$mode" == install ]]; then
    if [[ ! -e "$backup" ]]; then verify "$dest" "$old"; ln -T -- "$dest" "$backup"; fi
    verify "$backup" "$old"
fi
temp=$(mktemp --suffix=.ko -- "$base/.nvidia_rs.XXXXXXXX")
trap 'rm -f -- "$temp"' EXIT
install -m 0644 -- "$source" "$temp"
verify "$temp" "$expected"
sync -- "$temp"
mv -fT -- "$temp" "$dest"
sync -f -- "$base"
verify "$dest" "$expected"
echo "Готово: $dest ($mode)."
