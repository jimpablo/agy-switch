// 导出 App 图标的效果图（系统实际显示的样子：圆角遮罩、玻璃质感、阴影），用于 README。
// 用法：swift scripts/export-icon.swift <AgySwitch.app> <输出文件.png> [像素，默认 256]
//
// 图标的源文件是 App/AgySwitch/AppIcon.icon（Icon Composer 格式，图层是 SVG），
// 编译时由 Xcode 生成各种尺寸和外观。这里从编译好的 App 里取出系统渲染的结果。

import AppKit

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    FileHandle.standardError.write(Data("用法：swift scripts/export-icon.swift <AgySwitch.app> <输出文件.png> [像素]\n".utf8))
    exit(1)
}
let pixels = arguments.count > 3 ? Int(arguments[3]) ?? 256 : 256
let icon = NSWorkspace.shared.icon(forFile: arguments[1])

let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
NSGraphicsContext.restoreGraphicsState()

guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: arguments[2]))
