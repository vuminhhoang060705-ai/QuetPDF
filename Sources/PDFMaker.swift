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
    /// Ghi đè kích thước ảnh / độ nén JPEG (dùng khi nén theo dung lượng).
    var maxSide: CGFloat? = nil
    var jpeg: CGFloat? = nil

    var side: CGFloat { maxSide ?? quality.maxSide }
    var jpegQ: CGFloat { jpeg ?? quality.jpeg }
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
func reviewEnabled() -> Bool { UserDefaults.standard.bool(forKey: "review") }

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
                     filters: [ScanFilter]? = nil, progress: ((Int) -> Void)? = nil) throws -> String {
        try make(count: images.count, image: { images[$0] }, options: options, title: title, to: url,
                 pageFilter: filters.map { f -> (Int) -> ScanFilter in { i in i < f.count ? f[i] : options.filter } },
                 progress: progress)
    }

    /// Tạo PDF từ count trang; ảnh từng trang lấy dần qua image(i) để đỡ tốn RAM.
    /// Trả về toàn bộ chữ nhận dạng được.
    @discardableResult
    static func make(count: Int, image: (Int) -> UIImage?, options: PDFOptions, title: String, to url: URL,
                     pageFilter: ((Int) -> ScanFilter)? = nil, progress: ((Int) -> Void)? = nil) throws -> String {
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
                    let n = normalized(img, maxSide: options.side)
                    let f = filtered(n, pageFilter?(i) ?? options.filter)
                    guard let page = jpegImage(f, quality: options.jpegQ) else { return }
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

    /// Xoay ảnh 90° theo chiều kim đồng hồ.
    static func rotate90(_ img: UIImage) -> UIImage {
        let s = img.size
        let f = UIGraphicsImageRendererFormat()
        f.scale = img.scale
        f.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: s.height, height: s.width), format: f).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: s.height, y: 0)
            cg.rotate(by: .pi / 2)
            img.draw(in: CGRect(origin: .zero, size: s))
        }
    }

    /// Thu nhỏ, xoay (số lần 90°) rồi cắt theo khung chuẩn hoá 0…1.
    static func prepare(_ img: UIImage, turns: Int, crop: CGRect, maxSide: CGFloat) -> UIImage {
        var n = normalized(img, maxSide: maxSide)
        for _ in 0..<((turns % 4 + 4) % 4) { n = rotate90(n) }
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        if crop != full, let cg = n.cgImage {
            let w = CGFloat(cg.width), h = CGFloat(cg.height)
            let r = CGRect(x: crop.minX * w, y: crop.minY * h, width: crop.width * w, height: crop.height * h).integral
            if let c = cg.cropping(to: r) { n = UIImage(cgImage: c) }
        }
        return n
    }

    /// CCCD / thẻ: mỗi trang A4 đặt 2 mặt thẻ đúng kích thước thật (85,6 × 54 mm).
    static func makeIDCards(images: [UIImage], options: PDFOptions, title: String, to url: URL) throws {
        let fmt = UIGraphicsPDFRendererFormat()
        fmt.documentInfo = [
            kCGPDFContextTitle as String: title,
            kCGPDFContextCreator as String: "Quét PDF"
        ]
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        let cardW: CGFloat = 85.6 / 25.4 * 72
        let cardH: CGFloat = 53.98 / 25.4 * 72
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: fmt)
        try renderer.writePDF(to: url) { ctx in
            var i = 0
            while i < images.count {
                ctx.beginPage()
                UIColor.white.setFill()
                UIRectFill(pageRect)
                for j in 0..<2 where i + j < images.count {
                    autoreleasepool {
                        var n = normalized(images[i + j], maxSide: min(options.side, 1800))
                        if n.size.height > n.size.width { n = rotate90(n) }
                        let f = filtered(n, options.filter)
                        guard let img = jpegImage(f, quality: max(options.jpegQ, 0.75)) else { return }
                        let box = CGRect(x: (pageRect.width - cardW) / 2, y: 130 + CGFloat(j) * (cardH + 80),
                                         width: cardW, height: cardH)
                        let k = min(box.width / img.size.width, box.height / img.size.height)
                        let w = img.size.width * k, h = img.size.height * k
                        let r = CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
                        img.draw(in: r)
                        UIColor(white: 0.8, alpha: 1).setStroke()
                        let path = UIBezierPath(rect: r)
                        path.lineWidth = 0.5
                        path.stroke()
                    }
                }
                i += 2
            }
        }
    }
}

// MARK: - Chữ mờ (watermark)

struct WatermarkSpec {
    var text: String
    var color: UIColor
    var opacity: CGFloat
    var scale: CGFloat
    var tiled: Bool

    /// Vẽ trong hệ toạ độ UIKit (gốc trên-trái) của trang kích thước size.
    func draw(in cg: CGContext, size: CGSize) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        UIGraphicsPushContext(cg)
        defer { UIGraphicsPopContext() }
        cg.saveGState()
        cg.translateBy(x: size.width / 2, y: size.height / 2)
        cg.rotate(by: -atan2(size.height, size.width))
        let diag = hypot(size.width, size.height)
        var fs = min(size.width, size.height) * scale
        func attr(_ f: CGFloat) -> NSAttributedString {
            NSAttributedString(string: t, attributes: [
                .font: UIFont.boldSystemFont(ofSize: f),
                .foregroundColor: color.withAlphaComponent(opacity)
            ])
        }
        var s = attr(fs)
        if !tiled, s.size().width > diag * 0.85 {
            fs *= diag * 0.85 / s.size().width
            s = attr(fs)
        }
        let w = s.size()
        if tiled {
            let stepY = w.height * 3
            let stepX = w.width + fs * 3
            var y = -diag / 2
            var row = 0
            while y < diag / 2 {
                var x = -diag / 2 - (row % 2 == 0 ? 0 : stepX / 2)
                while x < diag / 2 {
                    s.draw(at: CGPoint(x: x, y: y))
                    x += stepX
                }
                y += stepY
                row += 1
            }
        } else {
            s.draw(at: CGPoint(x: -w.width / 2, y: -w.height / 2))
        }
        cg.restoreGState()
    }
}

/// Kích thước trang (point) đã tính chiều xoay.
func rotatedSize(_ page: PDFPage) -> CGSize {
    var b = page.bounds(for: .mediaBox).size
    if page.rotation % 180 != 0 { b = CGSize(width: b.height, height: b.width) }
    return b
}
