#!/usr/bin/env bash
set -euo pipefail
here=$(dirname -- "$(realpath -- "$0")")
ffmpeg="$here/../work/media-580/ffmpeg-7.1.1/ffmpeg"
tmp=$(mktemp -d)
trap 'rm -f -- "$tmp/probe.h264"; rmdir -- "$tmp"' EXIT

export CUDA_DEVICE_ORDER=PCI_BUS_ID CUDA_VISIBLE_DEVICES=GPU-823f33c5-3ae0-287c-dc88-ad97bf9901e3
decode() {
    "$ffmpeg" -nostdin -loglevel error -c:v h264_cuvid -gpu 0 -i "$1" \
    -frames:v 1 -pix_fmt rgb24 -threads 1 -f rawvideo - | python3 -c '
import sys
data = sys.stdin.buffer.read()
if len(data) != 320*240*3: sys.exit("incomplete decoded frame")
if not all(g > 90 and r < 25 and b < 25 for r,g,b in zip(data[0::3],data[1::3],data[2::3])):
    sys.exit("decoded pixels differ from green")
print("RTX 3070 NVDEC pixel check PASS")'
}

rc=0
echo "NVDEC reference frame"
decode "$here/green-320x240.h264" || rc=1
if python3 -c 'import sys;sys.stdout.buffer.write(bytes([81])*(320*240) + bytes([91])*(160*120) + bytes([81])*(160*120))' |
    "$ffmpeg" -nostdin -loglevel error -f rawvideo -pixel_format yuv420p -video_size 320x240 -i pipe:0 -frames:v 1 \
    -pix_fmt yuv420p -c:v h264_nvenc -gpu 0 -f h264 "$tmp/probe.h264"; then
    echo "RTX 3070 NVENC PASS"
    decode "$tmp/probe.h264" || rc=1
else
    echo "RTX 3070 NVENC failed" >&2
    rc=1
fi
exit "$rc"
