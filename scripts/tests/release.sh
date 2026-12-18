#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

# 每个临时仓库只提供一个平台。用本地命令记录 gh 的参数，不连接 GitHub。
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GH_TOKEN GITHUB_TOKEN
mkdir "$scratch/bin"
cat > "$scratch/bin/gh" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" > ../release-args
EOF
chmod +x "$scratch/bin/gh"
export PATH="$scratch/bin:$PATH"

reject() {
    if "$@" > failure.log 2>&1; then
        echo "预期失败却成功：$*" >&2
        exit 1
    fi
}

check_platform() (
    platform="$1"
    version="$2"
    title="kiki $4 v$version"
    other="$5"
    export GITHUB_REF_NAME="$platform-v$version"
    installer="kiki-v$version-$3"
    repo="$scratch/$platform"
    mkdir -p "$repo/scripts" "$repo/apps/$platform" "$repo/dist"
    cp scripts/{release-version,publish-release}.sh "$repo/scripts/"
    cd "$repo"
    git init -q -b main
    printf '%s\n' "$version" > "apps/$platform/VERSION"
    git add apps scripts
    git commit -qm base
    git update-ref refs/remotes/origin/main HEAD
    git commit -q --allow-empty -m candidate
    git tag -a "$GITHUB_REF_NAME" -m "Notes for $platform"
    reject scripts/release-version.sh "--$platform" "$GITHUB_REF_NAME"
    git update-ref refs/remotes/origin/main HEAD
    reject scripts/release-version.sh "--$platform" "v$version"
    reject scripts/release-version.sh "--$platform" "$other-v$version"
    reject scripts/release-version.sh "--$platform" "$platform-v0.0.0"

    printf 'test installer\n' > "dist/$installer"
    (cd dist && sha256sum "$installer" > "$installer.sha256")
    NOTARIZED=false scripts/publish-release.sh "--$platform"
    printf '%s\n' release create "$GITHUB_REF_NAME" "$installer" "$installer.sha256" \
        --verify-tag --title "$title" --notes-file notes.md | diff -u - release-args
    grep -Fxq "Notes for $platform" dist/notes.md
    if [[ "$platform" == macos ]]; then
        grep -q '未经 Apple 公证' dist/notes.md
        NOTARIZED=true scripts/publish-release.sh --macos
    fi
    if grep -q '未经 Apple 公证' dist/notes.md; then exit 1; fi
    mv release-args previous-args
    (cd dist && sha256sum notes.md > "$installer.sha256")
    reject scripts/publish-release.sh "--$platform"
    (cd dist && sha256sum "$installer" > "$installer.sha256")
    echo damaged >> "dist/$installer"
    reject scripts/publish-release.sh "--$platform"
    test ! -e release-args
    mv "apps/$platform/VERSION" VERSION
    reject scripts/release-version.sh "--$platform"
    echo "$platform 独立发布检查通过"
)

check_platform windows 2.1.0 windows-x64-setup.exe Windows macos
check_platform macos 0.17.0 macos-arm64.dmg macOS windows
