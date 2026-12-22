#!/bin/sh
set -eu
mkdir -p .work
clang++ -O3 -std=c++17 source/pacific.cpp -o .work/paint
.work/paint | /opt/homebrew/bin/ffmpeg -v error -y -f rawvideo -pixel_format rgb24 -video_size 4096x2304 -i pipe:0 -frames:v 1 assets/pacific.png
