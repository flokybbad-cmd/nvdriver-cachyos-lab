#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
sha256sum -c SHA256SUMS
snapshot_number=${1:?Передайте номер снимка Snapper root}
[[ "$snapshot_number" =~ ^[1-9][0-9]*$ ]]
sudo test -d "/.snapshots/$snapshot_number/snapshot"
for relative in nvidia-rs/580.178.04/gv100.fw nvidia/580.178.04/gsp_ga10x.bin; do
    destination="/usr/lib/firmware/$relative"
    if sudo test -e "$destination" || sudo test -L "$destination"; then
        sudo cmp -- "firmware/$relative" "$destination"
        continue
    fi
    sudo install -D -m 0644 -- "firmware/$relative" "$destination"
    sudo cmp -- "firmware/$relative" "$destination"
    printf 'Добавлен %s\n' "$destination"
done
