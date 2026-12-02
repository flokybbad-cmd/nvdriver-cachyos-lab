#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
stage="$script_dir/../work/nvdriver-lts-stage"
backup=/home/puregothory/nvdriver-rollback-ih2fGyQM
[[ "$(cat "$backup/snapper-root-snapshot.txt")" == 26 ]]
test -s "$backup/boot.tar"
cd -- "$stage"
sha256sum -c SHA256SUMS
for module in modules/*.ko; do
    vermagic=$(modinfo -F vermagic "$module")
    [[ "$vermagic" == "6.18.65-1-cachyos-lts "* ]]
done
sudo -v
sudo test -d /.snapshots/26/snapshot

firmwares=(nvidia-rs/580.178.04/gv100.fw nvidia/580.178.04/gsp_ga10x.bin)
for firmware in "${firmwares[@]}"; do
    destination="/usr/lib/firmware/$firmware"
    if sudo test -e "$destination" || sudo test -L "$destination"; then
        sudo cmp -- "firmware/$firmware" "$destination"
    fi
done
for firmware in "${firmwares[@]}"; do
    destination="/usr/lib/firmware/$firmware"
    if ! sudo test -e "$destination"; then
        sudo install -D -m 0644 -- "firmware/$firmware" "$destination"
        printf 'Добавлен %s\n' "$destination"
    fi
    sudo cmp -- "firmware/$firmware" "$destination"
done
printf '%s\n' 'Прошивки проверены на хосте. Переключение драйвера и перезагрузка не запускались.'
