#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

# Also enforce the pin when the app is built directly from Xcode.
if [[ "${TARGET_NAME:-}" == Kiki ]]; then
    identity="$(macos_signing_identity)"
    if [[ "${CODE_SIGNING_ALLOWED:-}" != YES || "${EXPANDED_CODE_SIGN_IDENTITY:-}" != "$identity" ]]; then
        printf 'error: Xcode 签名与本机固定证书不符，请用 scripts/macos/build-app.sh 重新生成签名配置。\n' >&2
        exit 1
    fi
fi

case "${CONFIGURATION:-}" in
    Release) build_rust --release ;;
    Debug) build_rust ;;
    *) printf '不支持的 Xcode 构建配置：%s\n' "${CONFIGURATION:-}" >&2; exit 2 ;;
esac
