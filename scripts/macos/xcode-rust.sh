#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

case "${CONFIGURATION:-}" in
    Release) build_rust --release ;;
    Debug) build_rust ;;
    *) printf '不支持的 Xcode 构建配置：%s\n' "${CONFIGURATION:-}" >&2; exit 2 ;;
esac
