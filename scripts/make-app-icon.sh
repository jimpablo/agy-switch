#!/bin/bash
# 生成 App 图标的全部尺寸，写进 App/AgySwitch/Assets.xcassets/AppIcon.appiconset/。
# 用法：在仓库根目录运行 scripts/make-app-icon.sh（改了 scripts/render-icon.swift 之后）
set -euo pipefail

cd "$(dirname "$0")/.."
iconset=App/AgySwitch/Assets.xcassets/AppIcon.appiconset
work=$(mktemp -d -t agyswitch-icon)
trap 'rm -rf "$work"' EXIT
master="$work/icon-1024.png"

swift scripts/render-icon.swift "$master"

# macOS 需要的尺寸：16、32、128、256、512，各有 1x 和 2x
images=""
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        pixels=$((size * scale))
        name="icon_${size}x${size}@${scale}x.png"
        sips -z "$pixels" "$pixels" "$master" --out "$iconset/$name" >/dev/null
        images+="    { \"filename\" : \"$name\", \"idiom\" : \"mac\", \"scale\" : \"${scale}x\", \"size\" : \"${size}x${size}\" },
"
    done
done

cat >"$iconset/Contents.json" <<JSON
{
  "images" : [
${images%,
}
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON
echo "已生成 $iconset"
