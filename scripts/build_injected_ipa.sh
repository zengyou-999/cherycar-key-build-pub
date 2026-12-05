#!/bin/bash
# build_injected_ipa.sh
# 在 macOS 上把数字钥匙模块注入 CheryCar.app，产出可签名安装的 ipa。
#
# 前置：
#   xcode-select --install
#   brew install optool          （或 insert_dylib）
#   准备好 frameworks.zip（内含 IngeekDK.framework / Ares.framework）
#   也兼容直接传智云互联 ipa
#
# 用法：
#   ./build_injected_ipa.sh \
#       /path/to/cherycar.ipa \
#       /path/to/frameworks.zip \
#       ./out \
#       "Apple Development: 你的名字 (TEAMID)"     # 最后一个参数可省略
#

set -euo pipefail

CHERY_IPA="${1:?用法: $0 <cherycar.ipa> <frameworks.zip 或 智云互联.ipa> <输出目录> [签名证书]}"
SOURCE="${2:?需要 frameworks.zip（或智云互联 ipa）来提供 framework}"
OUT="${3:-./out}"
SIGN_ID="${4:-${CODESIGN_ID:-}}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# 支持通过环境变量覆盖源码位置（GitHub Actions 仓库里目录结构不同）
PORT_SRC="${IG_KEY_MODULE_SRC:-$(cd "$ROOT/../case_zhiyun/port/IGKeyModule" 2>/dev/null && pwd)}"
INJECT_SRC="${IG_INJECT_SRC:-$ROOT/injection}"
[[ -n "$PORT_SRC" && -d "$PORT_SRC" ]] || { echo "找不到 IGKeyModule 源码，设置 IG_KEY_MODULE_SRC" >&2; exit 1; }
[[ -d "$INJECT_SRC" ]] || { echo "找不到注入源码，设置 IG_INJECT_SRC" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
BUILD="$WORK/build"
mkdir -p "$BUILD" "$OUT"

echo "==> [1/7] 解包 CheryCar.ipa"
unzip -q "$CHERY_IPA" -d "$WORK/chery"
APP="$(find "$WORK/chery/Payload" -maxdepth 1 -name '*.app' | head -1)"
[[ -n "$APP" ]] || { echo "找不到 .app" >&2; exit 1; }
echo "    $APP"

echo "==> [1.5/7] 补齐蓝牙后台模式（SDK 的 CBPeripheralManager 状态恢复必需）"
PLIST="$APP/Info.plist"
PB=/usr/libexec/PlistBuddy
# UIBackgroundModes 不存在就建数组
if ! $PB -c "Print :UIBackgroundModes" "$PLIST" >/dev/null 2>&1; then
  $PB -c "Add :UIBackgroundModes array" "$PLIST"
fi
add_mode() {
  local mode="$1"
  # 已存在则跳过
  local i=0 found=0
  while true; do
    local v
    v=$($PB -c "Print :UIBackgroundModes:$i" "$PLIST" 2>/dev/null) || break
    [[ "$v" == "$mode" ]] && found=1 && break
    i=$((i+1))
  done
  if [[ $found -eq 0 ]]; then
    $PB -c "Add :UIBackgroundModes:$i string $mode" "$PLIST"
    echo "    已添加后台模式 $mode"
  fi
}
add_mode bluetooth-peripheral
add_mode bluetooth-central
# 外设权限文案（iOS 14+ 用 Always 那个即可，这里补一个避免旧系统告警）
if ! $PB -c "Print :NSBluetoothPeripheralUsageDescription" "$PLIST" >/dev/null 2>&1; then
  $PB -c "Add :NSBluetoothPeripheralUsageDescription string 用于车辆数字钥匙的蓝牙通信" "$PLIST"
fi

echo "==> [2/7] 准备 IngeekDK / Ares"
mkdir -p "$WORK/src"
unzip -q "$SOURCE" -d "$WORK/src"
FWROOT="$(dirname "$(find "$WORK/src" -maxdepth 6 -type d -name 'IngeekDK.framework' | head -1)")"
[[ -n "$FWROOT" && -d "$FWROOT/IngeekDK.framework" ]] || { echo "压缩包里找不到 IngeekDK.framework" >&2; exit 1; }
[[ -d "$FWROOT/Ares.framework" ]] || { echo "压缩包里找不到 Ares.framework" >&2; exit 1; }
mkdir -p "$APP/Frameworks"
for FW in IngeekDK Ares; do
  rm -rf "$APP/Frameworks/$FW.framework"
  cp -R "$FWROOT/$FW.framework" "$APP/Frameworks/$FW.framework"
  rm -rf "$APP/Frameworks/$FW.framework/_CodeSignature"
  echo "    $FW.framework"
done

echo "==> [3/7] 准备源码"
cp "$PORT_SRC"/*.m "$PORT_SRC"/*.h "$BUILD/"
cp "$INJECT_SRC"/*.m "$INJECT_SRC"/*.h "$BUILD/"

echo "==> [4/7] 编译 IGKeyInject.dylib"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun clang -arch arm64 \
  -isysroot "$SDK" \
  -miphoneos-version-min=17.0 \
  -dynamiclib -fobjc-arc -fobjc-runtime=ios-17.0 \
  -install_name '@rpath/IGKeyInject.dylib' \
  -F "$APP/Frameworks" \
  -framework Foundation -framework UIKit \
  -framework IngeekDK -framework Ares \
  -Wall -Wno-unused-parameter \
  "$BUILD/IGKeyModule.m" "$BUILD/IGKeyConfig.m" "$BUILD/IGKeyRuntime.m" "$BUILD/IGKeyInject.m" \
  -o "$BUILD/IGKeyInject.dylib"

echo "==> [5/7] 注入 dylib（追加 LC_LOAD_DYLIB）"
cp "$BUILD/IGKeyInject.dylib" "$APP/Frameworks/IGKeyInject.dylib"
BIN="$APP/CheryCar"
codesign --remove-signature "$BIN" 2>/dev/null || true
python3 "$ROOT/scripts/inject_macho.py" "$BIN" '@rpath/IGKeyInject.dylib' ''

echo "==> [6/7] 校验依赖"
otool -L "$BIN" | sed -n '1,12p'
echo "--- dylib 依赖"
otool -L "$APP/Frameworks/IGKeyInject.dylib" | sed -n '1,12p'

if [[ -n "$SIGN_ID" ]]; then
  echo "==> [7/7] 重签"
  for FW in IngeekDK Ares; do
    codesign --force --timestamp=none --sign "$SIGN_ID" \
      --preserve-metadata=identifier,flags "$APP/Frameworks/$FW.framework"
  done
  codesign --force --timestamp=none --sign "$SIGN_ID" "$APP/Frameworks/IGKeyInject.dylib"
  # Widget 也要签，否则桌面小组件装不上
  for APPEX in "$APP"/PlugIns/*.appex; do
    [[ -d "$APPEX" ]] || continue
    EXBIN="$(defaults read "$(pwd)/$APPEX/Info" CFBundleExecutable 2>/dev/null || true)"
    codesign --force --timestamp=none --sign "$SIGN_ID" "$APPEX" 2>/dev/null || true
  done
  codesign --force --timestamp=none --sign "$SIGN_ID" "$APP"
  codesign -vvv --deep --strict "$APP" || true
else
  echo "==> [7/7] 跳过签名（没有给证书）"
  echo "    后面用你的签名工具整体重签即可，务必连 Frameworks/ 一起签"
fi

echo "==> 打包"
cp -R "$WORK/chery/Payload" "$OUT/Payload"
(cd "$OUT" && zip -q -r cherycar_key.ipa Payload)
echo
echo "完成: $OUT/cherycar_key.ipa"
echo
echo "安装后："
echo "  1. 在 App 里正常登录一次"
echo "  2. 左上角/右下角出现「钥匙」悬浮按钮"
echo "  3. 点按钮 → 首次激活（人在车里） → 连接车辆 → 发送指令"
