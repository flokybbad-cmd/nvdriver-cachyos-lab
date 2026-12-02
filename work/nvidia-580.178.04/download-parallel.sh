#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
name=NVIDIA-Linux-x86_64-580.178.04-no-compat32.run
url=https://download.nvidia.com/XFree86/Linux-x86_64/580.178.04/$name
total=325655993
count=16
chunk=$(((total + count - 1) / count))
mkdir -p parts
pids=()
for ((index=0; index<count; index++)); do
    from=$((index * chunk))
    to=$(((index + 1) * chunk - 1))
    if ((to >= total)); then to=$((total - 1)); fi
    printf -v part 'parts/%02d' "$index"
    (
        expected=$((to - from + 1))
        for attempt in {1..25}; do
            have=0
            if [[ -f "$part" ]]; then have=$(stat -c %s "$part"); fi
            if ((have == expected)); then exit 0; fi
            ((have < expected)) || exit 1
            remaining=$((expected - have))
            curl -fsSL --connect-timeout 15 --max-time 90 \
                --range "$((from+have))-$to" --max-filesize "$remaining" \
                -o "$part.next" "$url" || true
            if [[ -s "$part.next" ]]; then
                cat "$part.next" >> "$part"
                truncate -s 0 "$part.next"
            fi
        done
        [[ "$(stat -c %s "$part")" == "$expected" ]]
    ) &
    pids+=("$!")
done
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
(( failed == 0 ))
mkdir -p verified
cat parts/[0-9][0-9] > "verified/$name"
cd verified
sha256sum -c "../$name.sha256sum"
