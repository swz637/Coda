#!/bin/bash
# 在 macOS 原生「终端」(Terminal.app) 中运行，构建带「正在播放」小组件的未签名 iOS IPA。
# 请勿在带嵌套沙箱拦截的工具终端内直接运行（Xcode 包解析会卡在 Resolve Package Graph）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
VERSION="${MARKETING_VERSION:-0.1.7}"
BUILD_NUMBER="${CURRENT_PROJECT_VERSION:-107}"
DD="${HOME}/Library/Caches/coda-widget-deriveddata"
OUT_IPA="${HOME}/Downloads/Coda-iOS-${VERSION}-widget.ipa"

# 1. 准备 XcodeGen（本机未安装 Homebrew 时自动下载官方预编译包到缓存目录）
XCODEGEN_BIN="$(command -v xcodegen || true)"
if [ -z "$XCODEGEN_BIN" ]; then
  XG_DIR="${HOME}/.cache/coda-xcodegen/2.49.1"
  XCODEGEN_BIN="$XG_DIR/xcodegen/bin/xcodegen"
  if [ ! -x "$XCODEGEN_BIN" ] && [ -x "${HOME}/.cache/coda-xcodegen/2.49.1-xcodegen/bin/xcodegen" ]; then
    XCODEGEN_BIN="${HOME}/.cache/coda-xcodegen/2.49.1-xcodegen/bin/xcodegen"
  fi
  if [ ! -x "$XCODEGEN_BIN" ]; then
    echo "==> 下载 XcodeGen 2.49.1 ..."
    mkdir -p "$XG_DIR"
    curl -L -f -o "$XG_DIR/xcodegen.zip" \
      "https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip"
    unzip -qo "$XG_DIR/xcodegen.zip" -d "$XG_DIR"
    chmod +x "$XCODEGEN_BIN"
  fi
fi

echo "==> 生成 Xcode 工程 ..."
(cd ios && "$XCODEGEN_BIN" generate)

echo "==> 编译未签名 Release iOS App（包含 CodaWidgets 扩展）..."
rm -rf "$DD/Build"
xcodebuild \
  -workspace ios/CodaIOS.xcworkspace \
  -scheme CodaIOS \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DD" \
  -disableAutomaticPackageResolution \
  -onlyUsePackageVersionsFromResolvedFile \
  -skipPackagePluginValidation \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  build

APP_DIR="$DD/Build/Products/Release-iphoneos/CodaIOS.app"
if [ ! -d "$APP_DIR" ]; then
  echo "错误：未找到构建产物 $APP_DIR" >&2
  exit 1
fi
if [ ! -d "$APP_DIR/PlugIns/CodaWidgets.appex" ]; then
  echo "错误：小组件扩展未嵌入到 PlugIns 目录" >&2
  exit 1
fi

echo "==> 打包 IPA 到 $OUT_IPA ..."
TMP_PAYLOAD="$(mktemp -d)"
trap 'rm -rf "$TMP_PAYLOAD"' EXIT
mkdir -p "$TMP_PAYLOAD/Payload"
cp -R "$APP_DIR" "$TMP_PAYLOAD/Payload/"
rm -f "$OUT_IPA"
(cd "$TMP_PAYLOAD" && /usr/bin/zip -qry "$OUT_IPA" Payload)

echo ""
echo "完成：$OUT_IPA"
shasum -a 256 "$OUT_IPA"
echo ""
echo "用 Sideloadly 侧载时请保持 Bundle ID 为 wow.caicai.coda（不要修改 Bundle ID 后缀），"
echo "不要勾选 Remove Extensions（移除扩展），这样覆盖安装可保留登录数据并保留小组件。"
