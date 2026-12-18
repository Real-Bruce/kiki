#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if (( $# > 1 )); then
    echo '用法：scripts/release-version.sh [--macos | vX.Y.Z]' >&2
    exit 2
fi

version_file=VERSION
if [[ "${1:-}" == --macos ]]; then
    version_file=apps/macos/VERSION
    shift
fi

version="$(<"$version_file")"
version="${version%$'\r'}"
part='(0|[1-9][0-9]{0,4})'
if [[ ! "$version" =~ ^$part\.$part\.$part$ ]] ||
    (( BASH_REMATCH[1] > 65535 || BASH_REMATCH[2] > 65535 || BASH_REMATCH[3] > 65535 )); then
    echo "$version_file 必须是 X.Y.Z 格式，各段为 0 至 65535 且无多余前导零。" >&2
    exit 1
fi

# 双平台发布标签沿用 Windows 版本，macOS 独立读取自己的版本。
if (( $# )); then
    if [[ "$1" != "v$version" ]]; then
        echo "标签 $1 与 VERSION 对应的 v$version 不一致。" >&2
        exit 1
    fi
    commit="$(git rev-parse --verify "refs/tags/$1^{commit}")"
    if [[ "$commit" != "$(git rev-parse HEAD)" ]] ||
        ! git merge-base --is-ancestor "$commit" refs/remotes/origin/main; then
        echo '标签必须指向本次检出的提交，且该提交已进入 origin/main。' >&2
        exit 1
    fi
fi
printf '%s\n' "$version"
