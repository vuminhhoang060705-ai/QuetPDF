import UIKit
import PDFKit
import Vision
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
    var ocr: Bool
}

/// Cài đặt hiện tại (đọc thẳng từ UserDefaults).
func currentOptions() -> PDFOptions {
    let d = UserDefaults.standard
    return PDFOptions(filter: ScanFilter(rawValue: d.string(forKey: "filter") ?? "") ?? .enhanced,
                      pageSize: PageSize(rawValue: d.string(forKey: "pageSize") ?? "") ?? .a4,
                      quality: PDFQuality(rawValue: d.string(forKey: "quality") ?? "") ?? .medium,
                      ocr: d.object(forKey: "ocr") as? Bool ?? true)
}

func autoNameEnabled() -> Bool { UserDefaults.standard.object(forKey: "autoName") as? Bool ?? true }

// MARK: - Nhận dạng chữ (OCR) ngay trên máy

struct OCRLine {
    let text: String
    let box: CGRect   // toạ độ chuẩn hoá 0…1, gốc ở dưới-trái
}

enum OCR {
    static func recognize(_ cg: CGImage) -> [OCRLine] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        let supported = (try? req.supportedRecognitionLanguages()) ?? []
        let want = ["vi-VT", "vi-VN", "vi", "en-US"].filter { supported.contains($0) }
        if want.contains(where: { $0.hasPrefix("vi") }) {
            req.recognitionLanguages = want
        } else {
            req.automaticallyDetectsLanguage = true
        }
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        try? handler.perform([req])
        return (req.results ?? []).compactMap { o in
            guard let c = o.topCandidates(1).first else { return nil }
            return OCRLine(text: c.string, box: o.boundingBox)
        }
    }

    /// Dòng đầu tiên có nghĩa, dùng để đặt tên file.
    static func title(from text: String) -> String? {
        for raw in text.split(whereSeparator: { $0.isNewline }) {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.filter({ $0.isLetter }).count >= 3 { return String(s.prefix(40)) }
        }
        return nil
    }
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

    /// Lớp chữ trong suốt đặt đúng vị trí trên ảnh → PDF tìm kiếm & sao chép được.
    static func drawText(_ lines: [OCRLine], in r: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for l in lines {
            let b = CGRect(x: r.minX + l.box.minX * r.width,
                           y: r.minY + (1 - l.box.maxY) * r.height,
                           width: l.box.width * r.width,
                           height: l.box.height * r.height)
            guard b.width > 2, b.height > 2 else { continue }
            let s = NSAttributedString(string: l.text, attributes: [
                .font: UIFont.systemFont(ofSize: b.height * 0.82),
                .foregroundColor: UIColor.clear
            ])
            let w = s.size().width
            guard w > 0 else { continue }
            ctx.saveGState()
            ctx.translateBy(x: b.minX, y: b.minY)
            ctx.scaleBy(x: b.width / w, y: 1)
            s.draw(at: .zero)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    /// Ảnh của một trang PDF có sẵn (đã tính chiều xoay).
    static func pageImage(_ page: PDFPage, maxSide: CGFloat) -> UIImage {
        var b = page.bounds(for: .mediaBox).size
        if page.rotation % 180 != 0 { b = CGSize(width: b.height, height: b.width) }
        let k = maxSide / max(b.width, b.height, 1)
        return page.thumbnail(of: CGSize(width: b.width * k, height: b.height * k), for: .mediaBox)
    }

    @discardableResult
    static func make(images: [UIImage], options: PDFOptions, title: String, to url: URL,
                     progress: ((Int) -> Void)? = nil) throws -> String {
        try make(count: images.count, image: { images[$0] }, options: options, title: title, to: url, progress: progress)
    }

    /// Tạo PDF từ count trang; ảnh từng trang lấy dần qua image(i) để đỡ tốn RAM.
    /// Trả về toàn bộ chữ nhận dạng được.
    @discardableResult
    static func make(count: Int, image: (Int) -> UIImage?, options: PDFOptions, title: String, to url: URL,
                     progress: ((Int) -> Void)? = nil) throws -> String {
        let fmt = UIGraphicsPDFRendererFormat()
        fmt.documentInfo = [
            kCGPDFContextTitle as String: title,
            kCGPDFContextCreator as String: "Quét PDF"
        ]
        var texts: [String] = []
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842), format: fmt)
        try renderer.writePDF(to: url) { ctx in
            for i in 0..<count {
                autoreleasepool {
                    progress?(i + 1)
                    guard let img = image(i) else { return }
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
                    if options.ocr, let cg = f.cgImage {
                        let lines = OCR.recognize(cg)
                        drawText(lines, in: drawRect, ctx: ctx.cgContext)
                        texts.append(lines.map { $0.text }.joined(separator: "\n"))
                    }
                }
            }
        }
        return texts.joined(separator: "\n\n")
    }
}
