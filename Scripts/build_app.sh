#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$PROJECT_DIR/dist"
APP_BUNDLE="$DIST_DIR/WGAppRouter.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
HELPERS_DIR="$CONTENTS_DIR/Helpers"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> 1. 定位 sing-box 二进制..."
SING_BOX_BIN="$(command -v sing-box || true)"
if [[ -z "$SING_BOX_BIN" && -x "/opt/homebrew/bin/sing-box" ]]; then
    SING_BOX_BIN="/opt/homebrew/bin/sing-box"
elif [[ -z "$SING_BOX_BIN" && -x "/usr/local/bin/sing-box" ]]; then
    SING_BOX_BIN="/usr/local/bin/sing-box"
fi

if [[ -z "$SING_BOX_BIN" || ! -x "$SING_BOX_BIN" ]]; then
    echo "错误：未找到 sing-box，请先执行 brew install sing-box" >&2
    exit 1
fi
echo "    使用 sing-box: $SING_BOX_BIN ($("$SING_BOX_BIN" version | head -n 1))"

echo "==> 2. 生成 AppIcon.icns..."
mkdir -p /tmp/wg-module-cache /tmp/wg-swiftpm
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/wg-module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/wg-module-cache}"
swift -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$PROJECT_DIR/Scripts/generate_icon.swift" "$PROJECT_DIR/Resources/AppIcon.icns"

echo "==> 3. 编译 Release 二进制（WGAppRouter 与 wg-router-daemon）..."
cd "$PROJECT_DIR"
SWIFTPM_ARGS=(--cache-path /tmp/wg-swiftpm/cache --config-path /tmp/wg-swiftpm/config --security-path /tmp/wg-swiftpm/security --disable-sandbox)
swift build -c release "${SWIFTPM_ARGS[@]}"
BIN_DIR="$(swift build -c release "${SWIFTPM_ARGS[@]}" --show-bin-path)"

echo "==> 4. 组装 WGAppRouter.app..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$HELPERS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/WGAppRouter" "$MACOS_DIR/WGAppRouter"
cp "$BIN_DIR/wg-router-daemon" "$HELPERS_DIR/wg-router-daemon"
cp "$SING_BOX_BIN" "$RESOURCES_DIR/sing-box"
cp "$PROJECT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$PROJECT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

if [[ -d "$PROJECT_DIR/Resources/rulesets" ]]; then
    mkdir -p "$RESOURCES_DIR/rulesets"
    cp "$PROJECT_DIR/Resources/rulesets/"*.srs "$RESOURCES_DIR/rulesets/"
    echo "    已内置离线规则集：$(ls "$RESOURCES_DIR/rulesets" | tr '\n' ' ')"
fi

chmod +x "$MACOS_DIR/WGAppRouter" "$HELPERS_DIR/wg-router-daemon" "$RESOURCES_DIR/sing-box"

echo "==> 5. 本地 Ad-hoc 签名并校验..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo ""
echo "✅ 打包完成：$APP_BUNDLE"
echo "   你可以直接运行：open \"$APP_BUNDLE\""
echo "   或拖入 /Applications 使用。"
