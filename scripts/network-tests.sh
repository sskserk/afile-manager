#!/bin/bash
# 047: the network test suite against the network target (real Bonjour, real SMB on this Mac).
#   scripts/network-tests.sh            start the target if needed, run the suite
#   scripts/network-tests.sh --down     …and stop the target afterwards
# Any failure, including a target that can't start, exits non-zero.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
scripts/network-target.sh up
status=0
FM_NETWORK_TESTS=1 swift test --filter 'Network' || status=$?
if [ "${1:-}" = "--down" ]; then scripts/network-target.sh down; fi
exit $status
