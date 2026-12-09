#!/usr/bin/env bash
# One-line bootstrap: fetch this repository at a ref and run install/install.sh from it.
# Usage: bash -c "$(curl -fsSL https://raw.githubusercontent.com/Cabacadosinformaticos/failclosed-gateway/main/install/bootstrap.sh)" _ [install.sh options]
# GW_REF overrides the ref (tag or branch); the default is the latest GitHub release tag,
# falling back to main when no release exists.
set -Eeuo pipefail

REPO=Cabacadosinformaticos/failclosed-gateway

msg() { printf '%s\n' "$*"; }
die() { printf '[error] %s\n' "$*" >&2; exit 1; }

for tool in curl tar; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
done

TMP_DIR=$(mktemp -d) || die "cannot create a temporary directory"
cleanup() {
    local status=$?
    trap - EXIT
    if [ "$status" -eq 0 ]; then
        rm -rf "$TMP_DIR"
    else
        printf '[error] install failed; the checkout is kept at %s\n' "$TMP_DIR" >&2
    fi
    exit "$status"
}
trap cleanup EXIT

resolve_ref() { # optional ref from the environment
    if [ -n "$1" ]; then
        printf '%s\n' "$1"
        return 0
    fi
    local tag
    tag=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null |
        sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1 || true)
    if [ -n "$tag" ]; then
        printf '%s\n' "$tag"
    else
        printf 'main\n'
    fi
}

REF=$(resolve_ref "${GW_REF:-}")
msg "Installing $REPO at ref $REF"
msg "Downloading https://codeload.github.com/$REPO/tar.gz/$REF"
curl -fsSL "https://codeload.github.com/$REPO/tar.gz/$REF" -o "$TMP_DIR/repo.tar.gz" ||
    die "download failed for ref $REF"
tar -xzf "$TMP_DIR/repo.tar.gz" -C "$TMP_DIR" || die "cannot unpack the repository tarball"
rm -f "$TMP_DIR/repo.tar.gz"

SRC=$(find "$TMP_DIR" -mindepth 1 -maxdepth 1 -type d -print -quit)
[ -n "$SRC" ] || die "the repository tarball is empty"
[ -f "$SRC/install/install.sh" ] || die "install/install.sh is missing from the downloaded repository"

msg "Running install/install.sh from $SRC"
bash "$SRC/install/install.sh" "$@"
