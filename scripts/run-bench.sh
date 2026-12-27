#!/usr/bin/env bash
# Build a benchmark (release) and run it with a temporary home folder.
#
# Usage: scripts/run-bench.sh PRODUCT [BUILD_ARGUMENT...]
set -euo pipefail

product=$1
shift
build=(swift build -c release --force-resolved-versions --product "$product" "$@")
# The build keeps the real home, where SwiftPM has its caches.
"${build[@]}"
products=$("${build[@]}" --show-bin-path)
command=("$products/$product")
# These name photos to measure, which may be on the NAS (docs/benchmarks/).
if [[ -n "${CHIDORI_M2_SOURCE_DIR:-}${CHIDORI_INDEX_FOLDERS:-}" ]]; then
  command=(--read-volumes "${command[@]}")
fi
bash "$(dirname "$0")/with-temporary-home.sh" "${command[@]}"
