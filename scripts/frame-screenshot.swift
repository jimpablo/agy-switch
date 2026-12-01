// 把窗口截图处理成 README 用的图：裁掉看板底部的空白（保留窗口原来的圆角），再加一圈窗口阴影。
//
// 用法：swift scripts/frame-screenshot.swift <窗口截图.png> <输出.png> [留白像素，默认 24]
//
// 截图本身的做法见 DESIGN §9.1：用演示模式（-sampleData）运行 Debug 版，截取窗口（带透明圆角、不带阴影）。
import AppKit

let args = CommandLine.arguments
guard args.count >= 3,
      let image = NSImage(contentsOfFile: args[1]),
      let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    FileHandle.standardError.write(Data("用法：swift scripts/frame-screenshot.swift <窗口截图.png> <输出.png> [留白像素]\n".utf8))
    exit(1)
}
let margin = args.count > 3 ? Int(args[3]) ?? 24 : 24
let width = source.width, height = source.height
let pixels = NSBitmapImageRep(cgImage: source)

/// 某个像素的颜色（y 从上往下数）
func color(_ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double, a: Double) {
    let c = pixels.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
    return (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
}

// 圆角半径：沿对角线找到第一个不透明的点，再换算成半径
var diagonal = 0
while color(diagonal, diagonal).a < 0.5 { diagonal += 1 }
let radius = Int(Double(diagonal) / (1 - 1 / 2.0.squareRoot())) + 1

// 底部空白的背景色。从下往上找，第一行和背景色不同的就是最后一个账号下面的分隔线
let background = color(width / 2, height - radius - 10)
func hasContent(_ y: Int) -> Bool {
    stride(from: width / 4, to: width * 3 / 4, by: 40).contains { x in
        let c = color(x, y)
        return abs(c.r - background.r) + abs(c.g - background.g) + abs(c.b - background.b) > 0.03
    }
}
var contentEnd = height - radius - 10
while contentEnd > 0 && !hasContent(contentEnd) { contentEnd -= 1 }

// 上半部分保留到分隔线下面一点；窗口最底下带圆角的那一条原样接在后面
let keptTop = contentEnd + 1 + margin
let bottomStrip = radius + 8
let newHeight = keptTop + bottomStrip
print("原图 \(width)×\(height)，圆角半径 \(radius)，内容到第 \(contentEnd) 行，裁成 \(width)×\(newHeight)")

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let alpha = CGImageAlphaInfo.premultipliedLast.rawValue
// CGContext 的原点在左下角，所以上半部分画在上面、底边那一条画在 y = 0
let window = CGContext(data: nil, width: width, height: newHeight, bitsPerComponent: 8, bytesPerRow: 0,
                       space: sRGB, bitmapInfo: alpha)!
window.draw(source.cropping(to: CGRect(x: 0, y: 0, width: width, height: keptTop))!,
            in: CGRect(x: 0, y: newHeight - keptTop, width: width, height: keptTop))
window.draw(source.cropping(to: CGRect(x: 0, y: height - bottomStrip, width: width, height: bottomStrip))!,
            in: CGRect(x: 0, y: 0, width: width, height: bottomStrip))

// 阴影：仿照系统截图的窗口阴影，四周留出空间
let padding = 90
let canvas = CGContext(data: nil, width: width + 2 * padding, height: newHeight + 2 * padding, bitsPerComponent: 8,
                       bytesPerRow: 0, space: sRGB, bitmapInfo: alpha)!
canvas.setShadow(offset: CGSize(width: 0, height: -24), blur: 70, color: CGColor(gray: 0, alpha: 0.45))
canvas.draw(window.makeImage()!, in: CGRect(x: padding, y: padding, width: width, height: newHeight))

let output = NSBitmapImageRep(cgImage: canvas.makeImage()!)
try output.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
