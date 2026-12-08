#!/bin/bash
# build_linux.sh —— 在 Linux（ubuntu runner）上用 clang + ld64.lld 交叉编译 iOS dylib 并注入 IPA
# 需要的环境变量：
#   SDK_PATH       iPhoneOS SDK 根目录（isysroot）
#   IG_KEY_MODULE_SRC / IG_INJECT_SRC  源码目录
# 用法：./scripts/build_linux.sh <cherycar.ipa> <frameworks.zip> <输出目录>

set -euo pipefail

CHERY_IPA="${1:?需要 cherycar.ipa}"
SOURCE="${2:?需要 frameworks.zip}"
OUT="${3:-./out}"

ROOT="$(cd "$(dirname "$0")" && pwd)"
MOD_SRC="${IG_KEY_MODULE_SRC:-$ROOT/../module}"
INJECT_SRC="${IG_INJECT_SRC:-$ROOT/../injection}"
SDK="${SDK_PATH:?需要 SDK_PATH}"

WORK="$(mktemp -d)"
BUILD="$WORK/build"
mkdir -p "$BUILD" "$OUT"

echo "==> [1/7] 解包 IPA"
unzip -q "$CHERY_IPA" -d "$WORK/chery"
APP="$(find "$WORK/chery/Payload" -maxdepth 1 -name '*.app' | head -1)"
[[ -n "$APP" ]] || { echo "找不到 .app" >&2; exit 1; }
echo "    $APP"

echo "==> [2/7] 补 Info.plist（后台模式 + 蓝牙权限说明）"
python3 - "$APP/Info.plist" <<'PY'
import plistlib, sys
p = sys.argv[1]
d = plistlib.load(open(p, 'rb'))
bg = set(d.get('UIBackgroundModes', []) or [])
bg |= {'bluetooth-peripheral', 'bluetooth-central'}
d['UIBackgroundModes'] = sorted(bg)
d.setdefault('NSBluetoothAlwaysUsageDescription', '用于车辆数字钥匙的蓝牙通信')
d.setdefault('NSBluetoothPeripheralUsageDescription', '用于车辆数字钥匙的蓝牙通信')
plistlib.dump(d, open(p, 'wb'), fmt=plistlib.FMT_BINARY)
print('    UIBackgroundModes =', d['UIBackgroundModes'])
PY

echo "==> [3/7] 放入 IngeekDK / Ares / bundle"
mkdir -p "$WORK/src"
unzip -q "$SOURCE" -d "$WORK/src"
FWDIR="$(find "$WORK/src" -maxdepth 7 -type d -name 'IngeekDK.framework' | head -1)"
[[ -n "$FWDIR" ]] || { echo "找不到 IngeekDK.framework" >&2; exit 1; }
FWROOT="$(dirname "$FWDIR")"
mkdir -p "$APP/Frameworks"
for FW in IngeekDK Ares; do
  rm -rf "$APP/Frameworks/$FW.framework"
  cp -R "$FWROOT/$FW.framework" "$APP/Frameworks/$FW.framework"
  rm -rf "$APP/Frameworks/$FW.framework/_CodeSignature"
  echo "    $FW.framework"
done
BUNDLE="$(find "$WORK/src" -maxdepth 7 -type d -name 'IngeekDK.bundle' | head -1)"
if [[ -n "$BUNDLE" ]]; then
  rm -rf "$APP/IngeekDK.bundle"
  cp -R "$BUNDLE" "$APP/IngeekDK.bundle"
  echo "    IngeekDK.bundle"
fi

echo "==> [4/7] 编译 IGKeyInject.dylib（交叉编译 arm64 iOS）"
cp "$MOD_SRC"/*.m "$MOD_SRC"/*.h "$BUILD/"
cp "$INJECT_SRC"/*.m "$INJECT_SRC"/*.h "$BUILD/" 2>/dev/null || true
ls -1 "$BUILD"

clang -target arm64-apple-ios15.0 \
  -isysroot "$SDK" \
  -miphoneos-version-min=15.0 \
  -dynamiclib -fobjc-arc -fuse-ld=lld \
  -install_name '@rpath/IGKeyInject.dylib' \
  -rpath '@executable_path/Frameworks' \
  -F "$APP/Frameworks" \
  -framework Foundation -framework UIKit -framework Security \
  -framework IngeekDK -framework Ares \
  -Wall -Wno-unused-parameter -Wno-objc-method-access -Wno-deprecated-declarations \
  -Wno-nullability-completeness -Wno-incompatible-pointer-types \
  "$BUILD/IGKeyModule.m" "$BUILD/IGKeyInject.m" \
  -o "$BUILD/IGKeyInject.dylib"
echo "    编译 OK: $(stat -c%s "$BUILD/IGKeyInject.dylib") 字节"

echo "==> [5/7] 注入主二进制"
cp "$BUILD/IGKeyInject.dylib" "$APP/Frameworks/IGKeyInject.dylib"
python3 "$ROOT/inject_macho.py" "$APP/CheryCar" '@rpath/IGKeyInject.dylib' '@executable_path/Frameworks'

echo "==> [6/7] 结构校验"
python3 - "$APP/CheryCar" "$APP/Frameworks/IGKeyInject.dylib" <<'PY'
import struct, sys
def rpaths(p):
    d = open(p,'rb').read()
    n = struct.unpack_from('<I', d, 16)[0]; off=32; out=[]
    for _ in range(n):
        cmd,sz = struct.unpack_from('<II', d, off)
        if cmd == 0x8000001c:
            no = struct.unpack_from('<I', d, off+8)[0]
            out.append(bytes(d[off+no:off+sz]).split(b'\0')[0].decode())
        off += sz
    return out, d
rp, d = rpaths(sys.argv[1])
print('    主二进制 RPATH:', rp, '重复' if len(rp)!=len(set(rp)) else '(无重复)')
print('    LC_LOAD_DYLIB 注入:', b'@rpath/IGKeyInject.dylib' in d)
dl = open(sys.argv[2],'rb').read()
print('    dylib magic:', dl[:4].hex(), 'size:', len(dl))
good=[b'initSecureKeyWithConfiguration:success:failure:',b'queryLocalKey:',b'connectVehicleWithProperty:',b'disconnectVehicle:']
print('    安全链路缺失:', [g.decode() for g in good if g not in dl] or '无')
bad=[b'activateInCarWithCompletion:',b'bindAccountWithUserId:mobile:',b'enableVirtualkey',b'sendUserSession']
print('    危险流程残留:', [b.decode() for b in bad if b in dl] or '无')
PY

echo "==> [7/7] 打包"
rm -rf "$OUT/Payload"
cp -R "$WORK/chery/Payload" "$OUT/Payload"
rm -f "$OUT/cherycar_key.ipa"
(cd "$OUT" && zip -q -r cherycar_key.ipa Payload)
echo "完成: $OUT/cherycar_key.ipa ($(stat -c%s "$OUT/cherycar_key.ipa") 字节)"
