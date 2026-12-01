// 生成 App 图标（1024×1024 PNG）。用法：swift scripts/render-icon.swift <输出文件.png>
//
// 图案：双箭头循环环（切换账号）+ 环内三条长短不一的额度条（查看额度）。
// 画满整个正方形，圆角由系统按 macOS 的图标形状裁切。
// 全部用 Core Graphics 绘制，不用 SF Symbols（Apple 的许可不允许把它们用在 App 图标里）。

import AppKit

let size = 1024.0
let center = CGPoint(x: size / 2, y: size / 2)

func color(_ hex: UInt32, alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, alpha: alpha)
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("用法：swift scripts/render-icon.swift <输出文件.png>\n".utf8))
    exit(1)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// 背景：左上靛蓝 → 右下紫色
let background = CGGradient(colorsSpace: space, colors: [color(0x3B3FD8), color(0x7A2FD6)] as CFArray,
                            locations: [0, 1])!
context.drawLinearGradient(background, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])

// 左上方一层柔和的高光，让画面不那么平
let glow = CGGradient(colorsSpace: space, colors: [color(0xFFFFFF, alpha: 0.18), color(0xFFFFFF, alpha: 0)] as CFArray,
                      locations: [0, 1])!
context.drawRadialGradient(glow, startCenter: CGPoint(x: size * 0.3, y: size * 0.8), startRadius: 0,
                           endCenter: CGPoint(x: size * 0.3, y: size * 0.8), endRadius: size * 0.75, options: [])

// 双箭头循环环：两段圆弧，各带一个箭头，顺时针首尾相接
let ringRadius = 318.0
let ringWidth = 58.0
let white = color(0xFFFFFF)
context.setStrokeColor(white)
context.setFillColor(white)
context.setLineWidth(ringWidth)
context.setLineCap(.round)

/// 画一段顺时针的圆弧（角度以度为单位，0° 在右边，逆时针为正），并在终点画箭头
func arcWithArrow(from start: Double, to end: Double) {
    let startAngle = start * .pi / 180
    let endAngle = end * .pi / 180
    context.addArc(center: center, radius: ringRadius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
    context.strokePath()

    // 箭头：在终点处，沿顺时针的切线方向
    let tip = CGPoint(x: center.x + ringRadius * cos(endAngle), y: center.y + ringRadius * sin(endAngle))
    let tangent = CGPoint(x: sin(endAngle), y: -cos(endAngle))   // 顺时针方向
    let normal = CGPoint(x: cos(endAngle), y: sin(endAngle))      // 指向圆外
    let length = 120.0
    let halfWidth = 86.0
    let front = CGPoint(x: tip.x + tangent.x * length * 0.55, y: tip.y + tangent.y * length * 0.55)
    let back = CGPoint(x: tip.x - tangent.x * length * 0.45, y: tip.y - tangent.y * length * 0.45)
    context.move(to: front)
    context.addLine(to: CGPoint(x: back.x + normal.x * halfWidth, y: back.y + normal.y * halfWidth))
    context.addLine(to: CGPoint(x: back.x - normal.x * halfWidth, y: back.y - normal.y * halfWidth))
    context.closePath()
    context.fillPath()
}

arcWithArrow(from: 160, to: 30)    // 上半圈：从左往右
arcWithArrow(from: -20, to: -150)  // 下半圈：从右往左

// 环内的三条额度条：浅色的底槽 + 白色的已填充部分
let barWidth = 330.0
let barHeight = 58.0
let barGap = 36.0
let fills = [0.86, 0.48, 0.68]
let totalHeight = Double(fills.count) * barHeight + Double(fills.count - 1) * barGap
for (index, fill) in fills.enumerated() {
    let y = center.y + totalHeight / 2 - barHeight - Double(index) * (barHeight + barGap)
    let x = center.x - barWidth / 2
    let track = CGPath(roundedRect: CGRect(x: x, y: y, width: barWidth, height: barHeight),
                       cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil)
    context.addPath(track)
    context.setFillColor(color(0xFFFFFF, alpha: 0.26))
    context.fillPath()
    let filled = CGPath(roundedRect: CGRect(x: x, y: y, width: barWidth * fill, height: barHeight),
                        cornerWidth: barHeight / 2, cornerHeight: barHeight / 2, transform: nil)
    context.addPath(filled)
    context.setFillColor(white)
    context.fillPath()
}

let image = context.makeImage()!
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = CGImageDestinationCreateWithURL(output as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else {
    FileHandle.standardError.write(Data("写入失败：\(output.path)\n".utf8))
    exit(1)
}
