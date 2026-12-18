#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
KF_MULTITAB_HOURS=8 NSUnbufferedIO=YES swift test --filter Reader065Tests.testPressureAndMultiTabReading 2>&1 | tee .build/reader-multitab-8h.log
grep -q 'KFMultiTab switches=' .build/reader-multitab-8h.log
