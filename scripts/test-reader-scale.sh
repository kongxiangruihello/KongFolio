#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export KF_RECORDS="${KF_RECORDS:-100000}"
export KF_CLOSE_ROUNDS="${KF_CLOSE_ROUNDS:-100}"
swift test --filter 'ReaderScaleTests|ReaderPersistenceTests'
