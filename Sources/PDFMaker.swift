import UIKit
import PDFKit
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - Tuỳ chọn xuất PDF

enum ScanFilter: String, CaseIterable, Identifiable {
    case color, enhanced, gray, bw
    var id: String { rawValue }
    var title: String {
        switch self {
        case .color: return "Gốc"
        case .enhanced: return "Làm rõ"
        case .gray: return "Xám"
        case .bw: return "Đen trắng"
        }
    }
    var icon: String {
        switch self {
        case .color: return "photo"
        case .enhanced: return "wand.and.stars"
        case .gray: return "circle.lefthalf.filled"
        case .bw: return "doc.plaintext"
        }
    }
}

enum PageSize: String, CaseIterable, Identifiable {
    case fit, a4, letter
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fit: return "Theo ảnh"
        case .a4: return "A4"
        case .letter: return "Letter"
        }
    }
    /// Khổ đứng tính bằng point (1/72 inch).
    var portrait: CGSize? {
        switch self {
        case .fit: return nil
        case .a4: return CGSize(width: 595, height: 842)
        case .letter: return CGSize(width: 612, height: 792)
        }
    }
}

enum PDFQuality: String, CaseIterable, Identifiable {
    case low, medium, high
    var id: String { rawValue }
    var title: String {
        switch self {
        case .low: return "Nhẹ"
        case .medium: return "Vừa"
        case .high: return "Nét"
        }
    }
    var maxSide: CGFloat {
        switch self {
        case .low: return 1400
        case .medium: return 2000
        case .high: return 3000
        }
    }
    var jpeg: CGFloat {
        switch self {
        case .low: return 0.5
        case .medium: return 0.7
        case .high: return 0.88
        }
    }
}

struct PDFOptions {
    var filter: ScanFilter
    var pageSize: PageSize
    var quality: PDFQuality
}

// MARK: - Tạo PDF

enum PDFMaker {
    static let ci = CIContext()

    /// Vẽ lại ảnh: xoay đúng chiều, thu nhỏ theo chất lượng.
    static func normalized(_ img: UIImage, maxSide: CGFloat) -> UIImage {
        let s = img.size
        let k = min(1, maxSide / max(s.width, s.height, 1))
        let target = CGSize(width: max(1, (s.width * k).rounded()), height: max(1, (s.height * k).rounded()))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return UIGraphicsImageRenderer(size: target, format: f).image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: target))
            img.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    static func filtered(_ img: UIImage, _ filter: ScanFilter) -> UIImage {
        guard filter != .color, let cg = img.cgImage else { return img }
        let src = CIImage(cgImage: cg)
        var out = src
        switch filter {
        case .color:
            break
        case .enhanced:
            let c = CIFilter.colorControls()
            c.inputImage = out; c.contrast = 1.18; c.saturation = 1.08; c.brightness = 0.03
            out = c.outputImage ?? out
            let s = CIFilter.sharpenLuminance()
            s.inputImage = out; s.sharpness = 0.45
            out = s.outputImage ?? out
        case .gray:
            let m = CIFilter.photoEffectMono()
            m.inputImage = out
            out = m.outputImage ?? out
            let c = CIFilter.colorControls()
            c.inputImage = out; c.contrast = 1.12; c.brightness = 0.02
            out = c.outputImage ?? out
        case .bw:
            let c = CIFilter.colorControls()
            c.inputImage = out; c.saturation = 0; c.contrast = 2.3; c.brightness = 0.16
            out = c.outputImage ?? out
            let s = CIFilter.sharpenLuminance()
            s.inputImage = out; s.sharpness = 0.6
            out = s.outputImage ?? out
        }
        guard let res = ci.createCGImage(out, from: src.extent) else { return img }
        return UIImage(cgImage: res)
    }

    /// Ảnh JPEG đã nén – PDF sẽ nhúng thẳng dữ liệu JPEG nên file nhẹ.
    static func jpegImage(_ img: UIImage, quality: CGFloat) -> UIImage? {
        guard let data = img.jpegData(compressionQuality: quality),
              let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: cg)
    }

    static func make(images: [UIImage], options: PDFOptions, title: String, to url: URL) throws {
        let fmt = UIGraphicsPDFRendererFormat()
        fmt.documentInfo = [
            kCGPDFContextTitle as String: title,
            kCGPDFContextCreator as String: "Quét PDF"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842), format: fmt)
        try renderer.writePDF(to: url) { ctx in
            for img in images {
                autoreleasepool {
                    let n = normalized(img, maxSide: options.quality.maxSide)
                    let f = filtered(n, options.filter)
                    guard let page = jpegImage(f, quality: options.quality.jpeg) else { return }
                    let px = page.size
                    var pageRect: CGRect
                    var drawRect: CGRect
                    if var base = options.pageSize.portrait {
                        if px.width > px.height { base = CGSize(width: base.height, height: base.width) }
                        pageRect = CGRect(origin: .zero, size: base)
                        let margin: CGFloat = 14
                        let box = pageRect.insetBy(dx: margin, dy: margin)
                        let k = min(box.width / px.width, box.height / px.height)
                        let w = px.width * k, h = px.height * k
                        drawRect = CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
                    } else {
                        let k = 842 / max(px.width, px.height)
                        pageRect = CGRect(x: 0, y: 0, width: px.width * k, height: px.height * k)
                        drawRect = pageRect
                    }
                    ctx.beginPage(withBounds: pageRect, pageInfo: [:])
                    UIColor.white.setFill()
                    UIRectFill(pageRect)
                    page.draw(in: drawRect)
                }
            }
        }
    }
}
