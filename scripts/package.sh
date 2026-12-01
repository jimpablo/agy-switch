#!/bin/bash
# 打安装包：编译 Release 版（Intel + Apple Silicon 通用），打成 dist/AgySwitch-<版本>.dmg。
# 用法：在仓库根目录运行 scripts/package.sh
#
# - 没有加入 Apple Developer Program，App 只有"仅本机运行"的临时签名（ad-hoc），没有公证。
#   用户第一次打开时要在"系统设置 → 隐私与安全性"里点"仍要打开"（见 README）。
# - 版本号取自 Xcode 项目里的 MARKETING_VERSION。
# - 中间文件放在系统临时文件夹里，不在仓库里留下任何东西（除了 dist/ 里的安装包）。
set -euo pipefail

cd "$(dirname "$0")/.."
work=$(mktemp -d -t agyswitch-package)
# 结束时删掉临时文件夹：里面那份 App 和正式安装的 bundleID 相同，留着可能被系统当成另一份 AgySwitch
trap 'rm -rf "$work"' EXIT

echo "==> 编译 Release 版"
xcodebuild -project App/AgySwitch.xcodeproj -scheme AgySwitch -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/DerivedData" \
    build >"$work/build.log" 2>&1 || { tail -30 "$work/build.log"; echo "编译失败，完整日志：$work/build.log"; exit 1; }

app="$work/DerivedData/Build/Products/Release/AgySwitch.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
echo "    版本 ${version}，架构：$(lipo -archs "$app/Contents/MacOS/AgySwitch")"
codesign --verify --deep --strict "$app"

echo "==> 打包 DMG"
# DMG 里放 App 和一个指向"应用程序"文件夹的快捷方式，用户拖过去就装好了
staging="$work/staging"
mkdir -p "$staging" dist
cp -R "$app" "$staging/"
ln -s /Applications "$staging/Applications"
dmg="dist/AgySwitch-$version.dmg"
# UDZO：压缩的只读镜像，兼容性最好。先生成在临时文件夹里，再移到 dist/（同名的旧安装包会被替换）
diskutil image create from --format UDZO --volumeName "AgySwitch $version" "$staging" "$work/AgySwitch.dmg" \
    >"$work/dmg.log" 2>&1 || { cat "$work/dmg.log"; echo "打包 DMG 失败"; exit 1; }
mv -f "$work/AgySwitch.dmg" "$dmg"

echo "==> 完成：${dmg}（$(du -h "$dmg" | cut -f1)）"
echo "    SHA-256：$(shasum -a 256 "$dmg" | cut -d' ' -f1)"
