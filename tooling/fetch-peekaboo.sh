#!/usr/bin/env bash
# Fetch the pinned Peekaboo CLIs used by Mac control.
#
#   peekaboo 4.9.8        macOS 15+  -> app/macos/Resources/peekaboo
#   peekaboo 3.0.0-beta1  macOS 14   -> app/macos/Resources/peekaboo-legacy
#
# 4.9.8 is the current helper: full tool set, daemon, remote bridge.
# 3.0.0-beta1 is the last release whose CLI manifest declares `.macOS(.v14)`
# (macOS 15.0 from v3.0.0 on, see Apps/CLI/Package.swift at each tag). Its
# binary carries `LC_BUILD_VERSION minos 14.0`, so dyld loads it on Sonoma.
# Both are MIT, Copyright (c) 2025 Peter Steinberger.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fetch_peekaboo() {
  local version="$1" sha="$2" asset="$3" inner="$4" out="$5" files="$6" f
  local tmp="$TMP/$version"
  mkdir -p "$tmp" "$out"
  echo "Peekaboo $version -> $out"
  curl -fL --retry 3 -o "$tmp/peekaboo.tar.gz" \
    "https://github.com/openclaw/Peekaboo/releases/download/v$version/$asset"
  echo "$sha  $tmp/peekaboo.tar.gz" | shasum -a 256 -c -
  tar -xzf "$tmp/peekaboo.tar.gz" -C "$tmp"
  # shellcheck disable=SC2086
  for f in ${files//,/ }; do
    cp "$tmp/$inner/$f" "$out/"
  done
  chmod +x "$out/peekaboo"
}

fetch_peekaboo 4.9.8 5b82b246cd7b257b68d15e136a8234848a8e70a5999cdf5526993fb860685bfe \
  peekaboo-macos-arm64.tar.gz peekaboo-macos-arm64 \
  "$ROOT/app/macos/Resources/peekaboo" "peekaboo,libswiftCompatibilitySpan.dylib,LICENSE,VERSION"

fetch_peekaboo 3.0.0-beta1 76a87266cfdc28b03f6eafb750e7b46a38b0d79f203d4f60b42421c4d3f58c36 \
  peekaboo-macos-universal.tar.gz peekaboo-macos-universal \
  "$ROOT/app/macos/Resources/peekaboo-legacy" "peekaboo,LICENSE,VERSION"

echo "Peekaboo helpers ready."
