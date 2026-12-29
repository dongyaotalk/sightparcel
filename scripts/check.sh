#!/usr/bin/env bash
set -euo pipefail
policy="$(cd "$(dirname "$0")" && pwd)"
cd "${SIGHTPARCEL_TREE:-$policy/..}"
exec python3 "$policy/ci_plan.py" check "$@"
