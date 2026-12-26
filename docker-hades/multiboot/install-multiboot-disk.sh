#!/usr/bin/env bash
set -euo pipefail
# 向后兼容包装脚本：已整合至 install-libreelec.sh (--mode disk)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "${SCRIPT_DIR}/install-libreelec.sh" --mode disk "$@"
