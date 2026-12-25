#!/usr/bin/env bash
# 在 Linux 上交叉编译 Alxa iOS 客户端并打包 IPA（ad-hoc 签名，供 SideStore/AltStore/Gnoix 重签安装）。
# 依赖：clang、ld64.lld、一个 iPhoneOS SDK、ldid（可选，没有则生成未签名 IPA）。
#
# 用法：
#   SDK=/path/to/iPhoneOS16.5.sdk ./build-ipa.sh
#   LDID=/path/to/ldid SDK=... ./build-ipa.sh
set -euo pipefail
cd "$(dirname "$0")"

SDK="${SDK:?请设置 SDK 环境变量指向 iPhoneOS SDK，例如 SDK=~/sdks/iPhoneOS16.5.sdk}"
MIN_IOS="${MIN_IOS:-16.0}"
SDK_VERSION="${SDK_VERSION:-16.5}"
CLANG="${CLANG:-clang}"
LD64="${LD64:-ld64.lld}"
LDID="${LDID:-$(command -v ldid || true)}"
RCODESIGN="${RCODESIGN:-$(command -v rcodesign || true)}"
OUT_DIR="${OUT_DIR:-build}"
APP_NAME="Alxa"
BUNDLE_ID="app.altbridge.client"

# 图标以 base64 存在仓库里，缺失时先还原
[ -f AltBridge/Icons/Icon-1024.png ] || bash ./scripts/restore-icons.sh

APP_DIR="$OUT_DIR/Payload/$APP_NAME.app"
rm -rf "$OUT_DIR/Payload" "$OUT_DIR/obj"
mkdir -p "$APP_DIR" "$OUT_DIR/obj"

echo "==> 编译 (arm64, iOS $MIN_IOS+)"
OBJECTS=()
for src in AltBridge/*.m; do
  obj="$OUT_DIR/obj/$(basename "${src%.m}").o"
  "$CLANG" -target "arm64-apple-ios$MIN_IOS" \
    -isysroot "$SDK" \
    -fobjc-arc -fmodules -O2 -Wall -Wno-unused-parameter \
    -c "$src" -o "$obj"
  OBJECTS+=("$obj")
done

echo "==> 链接"
"$LD64" -arch arm64 \
  -platform_version ios "$MIN_IOS" "$SDK_VERSION" \
  -syslibroot "$SDK" \
  -o "$APP_DIR/$APP_NAME" \
  "${OBJECTS[@]}" \
  -framework UIKit -framework Foundation -framework Security \
  -framework SafariServices -framework QuartzCore -framework WebKit \
  -framework UserNotifications -framework UniformTypeIdentifiers \
  -lobjc -lSystem
chmod +x "$APP_DIR/$APP_NAME"

echo "==> 组装 .app"
cp AltBridge/Info.plist "$APP_DIR/Info.plist"
cp AltBridge/Icons/Icon-*.png "$APP_DIR/"
# 启动图散文件放包根目录：不经 Assets.car，UILaunchScreen 直接按名加载
cp AltBridge/Icons/AlxaLaunch2*.png "$APP_DIR/"
# 启动图资源目录（浅/深变体）：有 actool 就现编译，否则用预编译的 Assets.car
if [ -n "${ACTOOL:-}" ]; then
  mkdir -p "$OUT_DIR/assets"
  "$ACTOOL" AltBridge/Assets.xcassets --compile "$OUT_DIR/assets" \
    --platform iphoneos --minimum-deployment-target "$MIN_IOS" \
    --target-device iphone --target-device ipad --app-icon AppIcon >/dev/null
  cp "$OUT_DIR/assets/Assets.car" "$APP_DIR/"
  cp "$OUT_DIR"/assets/AppIcon*.png "$APP_DIR/" 2>/dev/null || true
elif [ -f AltBridge/Assets.car ]; then
  cp AltBridge/Assets.car "$APP_DIR/"
else
  # 无 actool 时没有 Assets.car（深色变体只在资源目录里），给包内 Info.plist
  # 补 CFBundleIconFiles 指向散文件图标兜底；源码 Info.plist 不写它，
  # 否则 Xcode 构建时浅色散文件会盖住资源目录的深色/着色变体。
  python3 - "$APP_DIR/Info.plist" <<'PYEOF'
import plistlib, sys
path = sys.argv[1]
with open(path, 'rb') as f: info = plistlib.load(f)
for key, files in (('CFBundleIcons', ['Icon-20','Icon-29','Icon-40','Icon-60']),
                   ('CFBundleIcons~ipad', ['Icon-20','Icon-29','Icon-40','Icon-76','Icon-83.5'])):
    info.setdefault(key, {}).setdefault('CFBundlePrimaryIcon', {})['CFBundleIconFiles'] = files
with open(path, 'wb') as f: plistlib.dump(info, f)
PYEOF
fi
# PkgInfo 让部分工具识别这是应用包
printf 'APPL????' > "$APP_DIR/PkgInfo"

if [ -n "$LDID" ] || [ -n "$RCODESIGN" ]; then
  echo "==> ad-hoc 签名"
  # entitlements 里带上 application-identifier，重签工具会按自己的团队改写
  cat > "$OUT_DIR/entitlements.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>application-identifier</key>
	<string>TEAMID.$BUNDLE_ID</string>
	<key>get-task-allow</key>
	<false/>
</dict>
</plist>
EOF
  # ldid 在某些文件系统（如 btrfs）上原地签名会失败，拷到临时目录签完再拷回
  TMP_DIR="$(mktemp -d)"
  cp "$APP_DIR/$APP_NAME" "$TMP_DIR/$APP_NAME"
  if [ -n "$LDID" ]; then
    "$LDID" "-S$OUT_DIR/entitlements.plist" "$TMP_DIR/$APP_NAME"
  else
    "$RCODESIGN" sign --binary-identifier "$APP_NAME" \
      --entitlements-xml-file "$OUT_DIR/entitlements.plist" "$TMP_DIR/$APP_NAME"
  fi
  cp "$TMP_DIR/$APP_NAME" "$APP_DIR/$APP_NAME"
  chmod +x "$APP_DIR/$APP_NAME"
  rm -rf "$TMP_DIR"
else
  echo "==> 未找到 ldid/rcodesign，生成未签名 IPA（重签工具同样可以处理）"
fi

IPA="$OUT_DIR/$APP_NAME.ipa"
rm -f "$IPA"
(cd "$OUT_DIR" && zip -qr "$APP_NAME.ipa" Payload)
echo "==> 完成: $IPA ($(du -h "$IPA" | cut -f1))"
