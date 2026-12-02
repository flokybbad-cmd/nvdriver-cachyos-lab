#!/usr/bin/env bash
set -euo pipefail
umask 077

if [[ "$(findmnt -n -o FSTYPE --target /)" != btrfs ]] ||
   [[ "$(findmnt -n -o TARGET --target /boot)" != /boot ]] ||
   [[ ! -c /dev/nvidiactl ]]; then
    echo 'Запустите скрипт в обычном терминале CachyOS на хосте.' >&2
    exit 1
fi

sudo -v
backup=$(mktemp -d "$HOME/nvdriver-rollback-XXXXXXXX")
printf 'Каталог отката: %s\n' "$backup"
sudo tar --one-file-system -C /boot -cf - . > "$backup/boot.tar"
tar -tf "$backup/boot.tar" > "$backup/boot-files.txt"
test -s "$backup/boot-files.txt"
boot_source=$(findmnt -n -o SOURCE --target /boot)
printf '%s\n' "$boot_source" > "$backup/boot-source.txt"
pacman -Q > "$backup/packages.txt"
uname -r > "$backup/kernel.txt"
lsmod > "$backup/modules.txt"
nvidia-smi -L > "$backup/gpus.txt"
for mode in r w p; do
    nvidia-smi topo -p2p "$mode" > "$backup/p2p-$mode.txt"
done
snapshot=$(sudo snapper -c root create --type single --read-only --description 'Before nvdriver LTS test' --print-number)
printf '%s\n' "$snapshot" > "$backup/snapper-root-snapshot.txt"
sudo snapper -c root list | tee "$backup/snapshots.txt"
printf '\nСнимок Snapper root: %s\nАрхив загрузочного раздела: %s/boot.tar\n' "$snapshot" "$backup"
