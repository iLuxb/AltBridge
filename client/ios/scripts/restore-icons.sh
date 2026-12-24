#!/usr/bin/env bash
# 图标 PNG 以 base64 文本形式存在仓库里（AltBridge/Icons/base64/*.b64），
# 克隆后运行一次这个脚本还原成 PNG，Xcode / CI 构建前都需要。
set -euo pipefail
cd "$(dirname "$0")/.."
decode() {
  # macOS 的 base64 用 -D，GNU 用 -d
  if base64 -D </dev/null >/dev/null 2>&1; then base64 -D -i "$1" -o "$2";
  else base64 -d "$1" > "$2"; fi
}
for f in AltBridge/Icons/base64/*.png.b64; do
  out="AltBridge/Icons/$(basename "${f%.b64}")"
  decode "$f" "$out"
done
echo "图标已还原到 AltBridge/Icons/"
