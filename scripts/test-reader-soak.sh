#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-8}" in
    8|24|72) export KF_SOAK_HOURS="${1:-8}" ;;
    *) echo 'Select 8, 24 or 72 hours.' >&2; exit 2 ;;
esac
mkdir -p .build
NSUnbufferedIO=YES swift test --filter ReaderScaleTests.testRepeatedOpenCloseReleasesDocumentAndBoundsCache 2>&1 | tee ".build/reader-soak-${KF_SOAK_HOURS}h.log"
