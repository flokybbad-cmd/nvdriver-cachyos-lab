#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
stage="$PWD/../nvdriver-lts-stage"
extractor="$PWD/../nvdriver/tools/extract_gv100_firmware.py"
name=NVIDIA-Linux-x86_64-580.178.04-no-compat32.run
cd verified
sha256sum -c "../$name.sha256sum"
unpacked=$(mktemp -d "$PWD/unpacked-XXXXXXXX")
sh "./$name" --extract-only --target "$unpacked/nvidia"
object=$(find "$unpacked/nvidia" -type f -path "*/nvidia/nv-kernel.o_binary" -print -quit)
test -n "$object"
gv100="$stage/firmware/nvidia-rs/580.178.04/gv100.fw"
manifest="$stage/gv100-firmware-pack.json"
python3 "$extractor" --rm-object "$object" --family gv100 --out "$gv100" --manifest "$manifest"
python3 "$extractor" --rm-object "$object" --family gv100 --out "$gv100" --manifest "$manifest" --check
gsp=$(find "$unpacked/nvidia" -type f -name gsp_ga10x.bin -print -quit)
test -n "$gsp"
install -m 0644 "$gsp" "$stage/firmware/nvidia/580.178.04/gsp_ga10x.bin"
cd "$stage"
find modules firmware tools -type f -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS
sha256sum -c SHA256SUMS
