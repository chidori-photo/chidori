#!/usr/bin/env bash
# Build a benchmark (release) and run it with a temporary home folder.
#
# Usage: scripts/run-bench.sh PRODUCT [BUILD_ARGUMENT...]
set -euo pipefail

product=$1
shift
scripts=$(cd "$(dirname "$0")" && pwd)
# The build keeps the real home, where SwiftPM has its caches.
bash "$scripts/swift-build.sh" -c release --force-resolved-versions --product "$product" "$@"
products=$(swift build -c release --show-bin-path "$@")
command=("$products/$product")
# These two can measure photos that somebody names, which may be on the NAS (docs/benchmarks/).
case $product in
  M2Bench) photos=${CHIDORI_M2_SOURCE_DIR:-} ;;
  IndexReadBench) photos=${CHIDORI_INDEX_FOLDERS:-} ;;
  *) photos="" ;;
esac
if [[ -n "$photos" ]]; then
  command=(--read-volumes "${command[@]}")
fi
bash "$(dirname "$0")/with-temporary-home.sh" "${command[@]}"
