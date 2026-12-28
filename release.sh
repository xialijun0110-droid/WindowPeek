#!/bin/bash
# 用法：./release.sh 1.2.0 [--dry-run]
set -euo pipefail
cd "$(dirname "$0")"
exec /usr/bin/python3 -B scripts/release.py "$@"
