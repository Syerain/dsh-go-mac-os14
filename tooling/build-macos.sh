#!/usr/bin/env bash
# 构建 macOS 版 DSH Go（Apple Silicon）。
#
#   bash tooling/build-macos.sh              # release .app
#   bash tooling/build-macos.sh --dmg        # 再打一个 DMG
#   bash tooling/build-macos.sh --debug      # debug 构建
#
# 前置：
#   - 完整 Xcode（不是只有 Command Line Tools）：sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
#   - Flutter 3.47.x（PATH 里有 flutter，或 FLUTTER=/path/to/flutter）
#   - 首次构建会自动生成 macOS 运行时（runtime/build-runtime-macos.sh，约 2–5 分钟）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/app"
mode=release
dmg=0

for arg in "$@"; do
  case "$arg" in
    --debug) mode=debug ;;
    --release) mode=release ;;
    --dmg) dmg=1 ;;
    -h | --help) sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "build-macos: 未知参数 $arg" >&2; exit 2 ;;
  esac
done

die() { echo "build-macos: $*" >&2; exit 1; }

# 1. Xcode：Flutter 的 macOS 目标用 xcodebuild，只有 Command Line Tools 不够。
#    装了 Xcode 但没 sudo xcode-select 切换时，用 DEVELOPER_DIR 指过去就行。
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "build-macos: xcodebuild 不可用（当前 $(xcode-select -p 2>/dev/null)）" >&2
  echo "  需要完整 Xcode：从 App Store 安装，然后任选其一：" >&2
  echo "    sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
  echo "    DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bash tooling/build-macos.sh" >&2
  echo "  首次安装后若提示需要组件/许可：sudo xcodebuild -runFirstLaunch && sudo xcodebuild -license accept" >&2
  exit 1
fi
echo "== Xcode $(xcodebuild -version | head -1)"

# 2. Flutter
if [[ -n "${FLUTTER:-}" ]]; then
  flutter="$FLUTTER"
elif command -v flutter >/dev/null; then
  flutter="$(command -v flutter)"
elif [[ -x "$ROOT/.tools/flutter/bin/flutter" ]]; then
  flutter="$ROOT/.tools/flutter/bin/flutter"
elif [[ -x "$ROOT/../.tools/flutter/bin/flutter" ]]; then
  flutter="$ROOT/../.tools/flutter/bin/flutter"
else
  die "找不到 flutter。装 Flutter 3.47.x，或用 FLUTTER=/path/to/flutter 指定"
fi

# 3. 运行时（首次，或版本变了：缓存可能还是旧的 tar）
runtime_version="$(sed -n 's/.*"runtimeVersion": "\([^"]*\)".*/\1/p' "$ROOT/runtime/build-runtime-macos.sh" | head -1)"
manifest_version="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("runtimeVersion",""))' "$APP/assets/runtime-macos/manifest.json" 2>/dev/null || true)"
if [[ ! -f "$APP/assets/runtime-macos/runtime-arm64.tar.gz" || ! -f "$APP/assets/runtime-macos/manifest.json" || "$manifest_version" != "$runtime_version" ]]; then
  echo "== 生成本机引擎运行时（版本 ${runtime_version:-?}，约 2–5 分钟）"
  rm -f "$APP/assets/runtime-macos/runtime-arm64.tar.gz" "$APP/assets/runtime-macos/manifest.json"
  bash "$ROOT/runtime/build-runtime-macos.sh"
fi

# 4. 构建
cd "$APP"
"$flutter" pub get
"$flutter" build macos "--$mode"

out="$APP/build/macos/Build/Products/$(tr '[:lower:]' '[:upper:]' <<<"${mode:0:1}")${mode:1}/dsh_go.app"
[[ -d "$out" ]] || die "构建完成但没找到 $out"

# Peekaboo 是原生 helper，作为 App 资源分发，不进入 Flutter 资源
# （否则 Android APK 也会多背几十 MB）。App 启动时按 macOS 版本把对应的一份
# 复制到 Application Support：macOS 15+ 用 4.9.8，macOS 14 用 3.0.0-beta1
# 兼容包（最后一个声明 .macOS(.v14) 的版本）。
peekaboo_src="$APP/macos/Resources/peekaboo"
peekaboo_legacy_src="$APP/macos/Resources/peekaboo-legacy"
if [[ ! -x "$peekaboo_src/peekaboo" || ! -x "$peekaboo_legacy_src/peekaboo" ]]; then
  bash "$ROOT/tooling/fetch-peekaboo.sh"
fi

# LC_BUILD_VERSION 的 minos 是 dyld 的硬门槛：4.9.8 必须 15.x，兼容包必须 14.x。
# 打包时兜底检查，避免把只在更高系统上能加载的 binary 装进 App。
check_minos() {
  local binary="$1" want="$2" label="$3"
  command -v vtool >/dev/null 2>&1 || return 0
  local got
  got="$(vtool -show-build "$binary" 2>/dev/null | awk '/minos/ {print $2; exit}')"
  [[ -n "$got" ]] || die "$label: 读不到 LC_BUILD_VERSION"
  [[ "${got%%.*}" == "$want" ]] || die "$label: minos $got，期望 $want.x"
  echo "  $label minos $got"
}

install_peekaboo() {
  local src="$1" dst="$2" major="$3" files="$4" label="$5" f
  [[ -x "$src/peekaboo" ]] || die "缺少 Peekaboo helper：$src"
  rm -rf "$dst"
  cp -R "$src" "$dst"
  chmod +x "$dst/peekaboo"
  for f in ${files//,/ }; do
    [[ -f "$dst/$f" ]] || die "Peekaboo 资源不完整：缺少 $f（$dst）"
  done
  check_minos "$dst/peekaboo" "$major" "$label"
}

install_peekaboo "$peekaboo_src" "$out/Contents/Resources/peekaboo" 15 \
  "peekaboo,libswiftCompatibilitySpan.dylib,VERSION,LICENSE" "Peekaboo 4.9.8"
install_peekaboo "$peekaboo_legacy_src" "$out/Contents/Resources/peekaboo-legacy" 14 \
  "peekaboo,VERSION,LICENSE" "Peekaboo 3.0.0-beta1"

# 运行时要完整：tar 和 manifest 必须都在 App 里，否则装上后「安装运行环境」会失败。
runtime_assets="$out/Contents/Frameworks/App.framework/Resources/flutter_assets/assets/runtime-macos"
for f in runtime-arm64.tar.gz manifest.json; do
  [[ -f "$runtime_assets/$f" ]] || die "运行时不完整：App 里缺少 $f（先跑 runtime/build-runtime-macos.sh）"
done
echo
echo "App: $out"
echo "运行：open \"$out\""

# 5. 可选 DMG
if ((dmg)); then
  version="$(grep -m1 '^version:' "$APP/pubspec.yaml" | awk '{print $2}' | cut -d+ -f1)"
  target="$APP/build/macos/dsh-go-mac-$version-macos-arm64.dmg"
  rm -f "$target"
  stage="$(mktemp -d)"
  cp -R "$out" "$stage/"
  ln -s /Applications "$stage/Applications"
  hdiutil create -volname "DSH Go Mac" -srcfolder "$stage" -ov -format UDZO "$target" >/dev/null
  rm -rf "$stage"
  echo "DMG: $target"
fi
