#!/bin/bash
# build_injected_ipa.sh  —— 重写版
# 把官方 IngeekDK 蓝牙钥匙模块注入 cherycar.ipa（纯 SwiftUI APP）。
#
# 与旧版的区别：
#   1. 模块换成新的 IGKeyModule/IGKeyInject（悬浮按钮触发，不依赖 SwiftUI 类 hook）
#   2. SDK 接口声明来自 IngeekDK 二进制真实 dump（IGIngeekSDK.h）
#   3. 配置宏从 IGKeyConfig.h 读取（CI sed 替换这里）
#
# 用法：
#   ./build_injected_ipa.sh <cherycar.ipa> <frameworks.zip|智云互联.ipa> <输出目录> [签名证书]
#
# 前置（macOS runner）：
#   xcode-select --install
#   python3 依赖：无（inject_macho.py 用标准库）
#

set -euo pipefail

CHERY_IPA="${1:?用法: $0 <cherycar.ipa> <frameworks.zip|智云互联.ipa> <输出目录> [签名证书]}"
SOURCE="${2:?需要 frameworks.zip 或智云互联 ipa 来提供 IngeekDK/Ares}"
OUT="${3:-./out}"
SIGN_ID="${4:-${CODESIGN_ID:-}}"

# 源码目录：优先环境变量（CI 用），否则脚本同级
ROOT="$(cd "$(dirname "$0")" && pwd)"
MOD_SRC="${IG_KEY_MODULE_SRC:-$ROOT/injection}"
INJECT_SRC="${IG_INJECT_SRC:-$ROOT/injection}"
[[ -d "$MOD_SRC" ]] || { echo "找不到模块源码: $MOD_SRC" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
BUILD="$WORK/build"
mkdir -p "$BUILD" "$OUT"

echo "==> [1/7] 解包 CheryCar.ipa"
unzip -q "$CHERY_IPA" -d "$WORK/chery"
APP="$(find "$WORK/chery/Payload" -maxdepth 1 -name '*.app' | head -1)"
[[ -n "$APP" ]] || { echo "找不到 .app" >&2; exit 1; }
echo "    $APP"

echo "==> [1.5/7] 补齐蓝牙权限与后台模式"
PLIST="$APP/Info.plist"
PB=/usr/libexec/PlistBuddy
if ! $PB -c "Print :UIBackgroundModes" "$PLIST" >/dev/null 2>&1; then
  $PB -c "Add :UIBackgroundModes array" "$PLIST"
fi
add_mode() {
  local mode="$1" i=0 found=0 v
  while true; do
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
if ! $PB -c "Print :NSBluetoothAlwaysUsageDescription" "$PLIST" >/dev/null 2>&1; then
  $PB -c "Add :NSBluetoothAlwaysUsageDescription string 用于车辆数字钥匙的蓝牙通信" "$PLIST"
fi

echo "==> [2/7] 准备 IngeekDK / Ares / IngeekDK.bundle"
mkdir -p "$WORK/src"
unzip -q "$SOURCE" -d "$WORK/src" || {
  # 若传的是 ipa，unzip 也能解开
  echo "    不是 zip？尝试按 ipa 处理" >&2
}
FWROOT="$(dirname "$(find "$WORK/src" -maxdepth 7 -type d -name 'IngeekDK.framework' | head -1)")"
[[ -n "$FWROOT" && -d "$FWROOT/IngeekDK.framework" ]] || { echo "找不到 IngeekDK.framework" >&2; exit 1; }
[[ -d "$FWROOT/Ares.framework" ]] || { echo "找不到 Ares.framework" >&2; exit 1; }
mkdir -p "$APP/Frameworks"
for FW in IngeekDK Ares; do
  rm -rf "$APP/Frameworks/$FW.framework"
  cp -R "$FWROOT/$FW.framework" "$APP/Frameworks/$FW.framework"
  rm -rf "$APP/Frameworks/$FW.framework/_CodeSignature"
  codesign --remove-signature "$APP/Frameworks/$FW.framework/$FW" 2>/dev/null || true
  echo "    $FW.framework"
done
# bundle 是 SDK 配置资源，必须一起带上
BUNDLE="$(find "$WORK/src" -maxdepth 7 -type d -name 'IngeekDK.bundle' | head -1)"
if [[ -n "$BUNDLE" ]]; then
  rm -rf "$APP/IngeekDK.bundle"
  cp -R "$BUNDLE" "$APP/IngeekDK.bundle"
  echo "    IngeekDK.bundle"
fi

echo "==> [3/7] 准备源码"
cp "$MOD_SRC"/*.m "$MOD_SRC"/*.h "$BUILD/"
# injection/ 里的 IGKeyInject.m 是 @load 注入入口，必须一起拷贝
if [ -n "${IG_INJECT_SRC:-}" ] && [ -d "$IG_INJECT_SRC" ]; then
  cp "$IG_INJECT_SRC"/*.m "$IG_INJECT_SRC"/*.h "$BUILD"/ 2>/dev/null || true
fi
ls -1 "$BUILD"

echo "==> [4/7] 编译 IGKeyInject.dylib"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun clang -arch arm64 \
  -isysroot "$SDK" \
  -miphoneos-version-min=17.0 \
  -dynamiclib -fobjc-arc -fobjc-runtime=ios-17.0 \
  -install_name '@rpath/IGKeyInject.dylib' \
  -rpath '@executable_path/Frameworks' \
  -F "$APP/Frameworks" \
  -framework Foundation -framework UIKit -framework Security \
  -framework IngeekDK -framework Ares \
  -Wall -Wno-unused-parameter -Wno-objc-method-access \
  "$BUILD/IGKeyModule.m" "$BUILD/IGKeyInject.m" \
  -o "$BUILD/IGKeyInject.dylib"

echo "==> [5/7] 注入 dylib（追加 LC_LOAD_DYLIB 到主二进制）"
cp "$BUILD/IGKeyInject.dylib" "$APP/Frameworks/IGKeyInject.dylib"
BIN="$APP/CheryCar"
codesign --remove-signature "$BIN" 2>/dev/null || true
# 一次调用同时追加 LC_LOAD_DYLIB(@rpath/IGKeyInject.dylib) 和 LC_RPATH(@executable_path/Frameworks)
python3 "$ROOT/inject_macho.py" "$BIN" '@rpath/IGKeyInject.dylib' '@executable_path/Frameworks'

echo "==> [6/7] 校验依赖"
otool -L "$BIN" | sed -n '1,14p'
echo "--- dylib 依赖"
otool -L "$APP/Frameworks/IGKeyInject.dylib" | sed -n '1,14p'

if [[ -n "$SIGN_ID" ]]; then
  echo "==> [7/7] 重签"
  for FW in IngeekDK Ares; do
    codesign --force --timestamp=none --sign "$SIGN_ID" \
      --preserve-metadata=identifier,flags "$APP/Frameworks/$FW.framework"
  done
  codesign --force --timestamp=none --sign "$SIGN_ID" "$APP/Frameworks/IGKeyInject.dylib"
  for APPEX in "$APP"/PlugIns/*.appex; do
    [[ -d "$APPEX" ]] && codesign --force --timestamp=none --sign "$SIGN_ID" "$APPEX" 2>/dev/null || true
  done
  codesign --force --timestamp=none --sign "$SIGN_ID" "$APP"
  codesign -vvv --deep --strict "$APP" || true
else
  echo "==> [7/7] 跳过签名（用你的签名工具整体重签，务必连 Frameworks/ 一起签）"
fi

echo "==> 打包"
cp -R "$WORK/chery/Payload" "$OUT/Payload"
(cd "$OUT" && zip -q -r cherycar_key.ipa Payload)
echo
echo "完成: $OUT/cherycar_key.ipa"
echo
echo "安装后："
echo "  1. App 里正常登录一次（让云端会话生效）"
echo "  2. 屏幕右侧出现蓝色 🔑 悬浮按钮"
echo "  3. 依次点 ①初始化 → ②连接（人要在车旁）→ ③看钥匙状态"
