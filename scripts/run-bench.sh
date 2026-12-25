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
bash "$(dirname "$0")/with-temporary-home.sh" "$products/$product"
