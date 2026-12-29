#!/bin/bash
# Optional. Neither tool is required to play the bundled video.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d)"
trap 'rm -f "$work/lake" "$work/lake.mp4"; rmdir "$work"' EXIT
swiftc -O Scripts/Fixtures/Lake.swift -o "$work/lake"
"$work/lake" | ffmpeg -v error -f rawvideo -pixel_format rgb24 -video_size 1280x720 \
    -framerate 24 -i - -an -filter:v scale=out_color_matrix=bt709,format=yuv420p \
    -colorspace bt709 -color_trc bt709 -color_primaries bt709 \
    -c:v libx264 -preset medium -crf 21 -g 48 \
    -bsf:v h264_metadata=colour_primaries=1:transfer_characteristics=1:matrix_coefficients=1 \
    -movflags +faststart+write_colr "$work/lake.mp4"
cp "$work/lake.mp4" PikPak/Resources/Lake.mp4
