#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# 在发布任务中重新核对标签和源码，附件名只从该平台版本生成。
tag="${GITHUB_REF_NAME:?缺少发布标签}"
version="$(scripts/release-version.sh "$1" "$tag")"
case "$1" in
    --windows)
        title="kiki Windows v$version"
        installer="kiki-v$version-windows-x64-setup.exe"
        ;;
    --macos)
        title="kiki macOS v$version"
        installer="kiki-v$version-macos-arm64.dmg"
        ;;
esac

cd dist
# 同时比对文件名和摘要，防止校验文件指向其他附件。
if [[ ! -s "$installer" ]] || ! sha256sum "$installer" | cmp -s - "$installer.sha256"; then
    echo "安装包或校验文件缺失、内容不符：$installer" >&2
    exit 1
fi
{
    if [[ "$1" == --macos && "${NOTARIZED:-}" != true ]]; then
        echo '> **macOS 提示**　本版 DMG 使用临时签名，未经 Apple 公证，macOS 可能会阻止打开。'
        echo
    fi
    git tag --list "$tag" --format='%(contents)'
} > notes.md
gh release create "$tag" "$installer" "$installer.sha256" \
    --verify-tag --title "$title" --notes-file notes.md
