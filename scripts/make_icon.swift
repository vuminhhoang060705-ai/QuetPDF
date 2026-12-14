import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let size = 1024
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { exit(1) }

// Nền xanh dương - xanh ngọc
let bg = [CGColor(red: 0.10, green: 0.45, blue: 0.98, alpha: 1),
          CGColor(red: 0.05, green: 0.78, blue: 0.72, alpha: 1)] as CFArray
let grad = CGGradient(colorsSpace: cs, colors: bg, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])

// Tờ giấy trắng gấp góc (gốc toạ độ ở dưới-trái)
let L: CGFloat = 302, R: CGFloat = 722, B: CGFloat = 222, T: CGFloat = 802, fold: CGFloat = 130
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.move(to: CGPoint(x: L, y: B))
ctx.addLine(to: CGPoint(x: R, y: B))
ctx.addLine(to: CGPoint(x: R, y: T - fold))
ctx.addLine(to: CGPoint(x: R - fold, y: T))
ctx.addLine(to: CGPoint(x: L, y: T))
ctx.closePath(); ctx.fillPath()
// Nếp gấp
ctx.setFillColor(CGColor(red: 0.78, green: 0.86, blue: 0.95, alpha: 1))
ctx.move(to: CGPoint(x: R - fold, y: T))
ctx.addLine(to: CGPoint(x: R - fold, y: T - fold))
ctx.addLine(to: CGPoint(x: R, y: T - fold))
ctx.closePath(); ctx.fillPath()

// Dòng chữ
ctx.setFillColor(CGColor(red: 0.75, green: 0.80, blue: 0.88, alpha: 1))
for (i, w) in [300.0, 340.0, 260.0].enumerated() {
    let y = 600 - CGFloat(i) * 70
    ctx.addPath(CGPath(roundedRect: CGRect(x: 362, y: y, width: CGFloat(w), height: 30), cornerWidth: 15, cornerHeight: 15, transform: nil))
    ctx.fillPath()
}
// Nhãn PDF đỏ
ctx.setFillColor(CGColor(red: 0.93, green: 0.22, blue: 0.25, alpha: 1))
ctx.addPath(CGPath(roundedRect: CGRect(x: 362, y: 280, width: 300, height: 110), cornerWidth: 26, cornerHeight: 26, transform: nil))
ctx.fillPath()
// Chữ "PDF" vẽ bằng khối
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { ctx.fill(CGRect(x: x, y: y, width: w, height: h)) }
// P
bar(392, 300, 18, 70); bar(392, 352, 56, 18); bar(392, 326, 56, 16); bar(434, 326, 16, 44)
// D
bar(482, 300, 18, 70); bar(482, 352, 50, 18); bar(482, 300, 50, 18); bar(526, 312, 18, 46)
// F
bar(576, 300, 18, 70); bar(576, 352, 62, 18); bar(576, 326, 48, 16)

// Khung ngắm quét ở 4 góc
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
ctx.setLineWidth(34); ctx.setLineCap(.round); ctx.setLineJoin(.round)
let m: CGFloat = 150, len: CGFloat = 130
let corners: [(CGPoint, CGFloat, CGFloat)] = [
    (CGPoint(x: m, y: 1024 - m), 1, -1), (CGPoint(x: 1024 - m, y: 1024 - m), -1, -1),
    (CGPoint(x: m, y: m), 1, 1), (CGPoint(x: 1024 - m, y: m), -1, 1)]
for (p, dx, dy) in corners {
    ctx.move(to: CGPoint(x: p.x, y: p.y + dy * len))
    ctx.addLine(to: p)
    ctx.addLine(to: CGPoint(x: p.x + dx * len, y: p.y))
    ctx.strokePath()
}

guard let img = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL,
                                                 UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
print("Icon saved to \(out)")
