import SwiftUI
import PDFKit
import PhotosUI
import VisionKit
import LocalAuthentication

// MARK: - Giao diện iOS 26/27: bo góc + Liquid Glass

enum Radius {
    static let card: CGFloat = 26
    static let thumb: CGFloat = 10
}

extension View {
    @ViewBuilder
    func glassBackground<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
        #else
        self.background(.regularMaterial, in: shape)
        #endif
    }

    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule) }
            else { self.buttonStyle(.bordered).buttonBorderShape(.capsule) }
        }
        #else
        if prominent { self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule) }
        else { self.buttonStyle(.bordered).buttonBorderShape(.capsule) }
        #endif
    }
}

func fmtSize(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

private let dateFmt: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "vi_VN")
    f.dateFormat = "dd/MM/yyyy HH:mm"
    return f
}()
func fmtDate(_ d: Date) -> String { dateFmt.string(from: d) }

// MARK: - Tài liệu đã lưu

struct PDFDoc: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var folder: URL { url.deletingLastPathComponent() }
    let date: Date
    let size: Int64
    let pages: Int
    let locked: Bool
}

struct FolderRef: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

struct ShareItem: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ShareFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct TextItem: Identifiable {
    let id = UUID()
    let text: String
}

enum DocSort: String, CaseIterable, Identifiable {
    case date, name, size
    var id: String { rawValue }
    var title: String {
        switch self {
        case .date: return "Mới nhất"
        case .name: return "Tên A–Z"
        case .size: return "Dung lượng lớn nhất"
        }
    }
}

func sameFile(_ a: URL, _ b: URL) -> Bool { a.standardizedFileURL.path == b.standardizedFileURL.path }

/// Chữ ký đã lưu (không hiện trong app Tệp).
enum SignatureStore {
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("signature.png")
    }
    static func load() -> UIImage? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: d)
    }
    static func save(_ img: UIImage) {
        try? img.pngData()?.write(to: url, options: .atomic)
    }
}

@MainActor
final class DocStore: ObservableObject {
    @Published var docs: [PDFDoc] = []
    @Published var folders: [FolderRef] = []
    @Published var busy = false
    @Published var status = ""

    /// Lưu sẵn số trang… theo ngày sửa + dung lượng, không phải mở lại từng PDF mỗi lần.
    private var meta: [String: PDFDoc] = [:]

    let root: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    init() { reload() }

    var totalSize: Int64 { docs.reduce(0) { $0 + $1.size } }

    func reload() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey]
        let top = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        var dirs: [URL] = []
        var files: [URL] = []
        for u in top {
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if u.lastPathComponent != "Inbox" { dirs.append(u) }
            } else {
                files.append(u)
            }
        }
        for d in dirs {
            files += (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        }
        folders = dirs.map { FolderRef(url: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var seen: [String: PDFDoc] = [:]
        docs = files.filter { $0.pathExtension.lowercased() == "pdf" }.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            let date = v?.contentModificationDate ?? Date()
            let size = Int64(v?.fileSize ?? 0)
            if let m = meta[u.path], m.date == date, m.size == size { seen[u.path] = m; return m }
            let d = PDFDocument(url: u)
            let doc = PDFDoc(url: u, date: date, size: size, pages: d?.pageCount ?? 0, locked: d?.isEncrypted ?? false)
            seen[u.path] = doc
            return doc
        }
        .sorted { $0.date > $1.date }
        meta = seen
    }

    func doc(for url: URL) -> PDFDoc? { docs.first { sameFile($0.url, url) } }
    func docs(in folder: URL) -> [PDFDoc] { docs.filter { sameFile($0.folder, folder) } }

    func defaultName() -> String {
        let f = DateFormatter()
        f.dateFormat = "dd-MM-yyyy HH.mm"
        return "Scan " + f.string(from: Date())
    }

    private func cleaned(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.newlines)
        let s = name.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? defaultName() : s
    }

    func uniqueURL(_ base: String, in folder: URL? = nil, excluding: URL? = nil) -> URL {
        let dir = folder ?? root
        let b = cleaned(base)
        var url = dir.appendingPathComponent(b).appendingPathExtension("pdf")
        var i = 2
        while FileManager.default.fileExists(atPath: url.path), !(excluding.map { sameFile($0, url) } ?? false) {
            url = dir.appendingPathComponent("\(b) (\(i))").appendingPathExtension("pdf")
            i += 1
        }
        return url
    }

    nonisolated private func report(_ s: String) {
        Task { @MainActor in self.status = s }
    }

    private func begin(_ s: String) { status = s; busy = true }

    // MARK: Thư mục

    func createFolder(_ name: String) -> URL? {
        let n = cleaned(name)
        var url = root.appendingPathComponent(n, isDirectory: true)
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appendingPathComponent("\(n) (\(i))", isDirectory: true)
            i += 1
        }
        guard (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)) != nil else { return nil }
        reload()
        return url
    }

    func renameFolder(_ f: FolderRef, to name: String) -> Bool {
        let dest = root.appendingPathComponent(cleaned(name), isDirectory: true)
        if sameFile(dest, f.url) { return true }
        guard !FileManager.default.fileExists(atPath: dest.path) else { return false }
        let ok = (try? FileManager.default.moveItem(at: f.url, to: dest)) != nil
        meta = [:]
        reload()
        return ok
    }

    func deleteFolder(_ f: FolderRef) {
        try? FileManager.default.removeItem(at: f.url)
        reload()
    }

    func move(_ url: URL, to folder: URL) -> URL? {
        if sameFile(url.deletingLastPathComponent(), folder) { return url }
        let dest = uniqueURL(url.deletingPathExtension().lastPathComponent, in: folder)
        guard (try? FileManager.default.moveItem(at: url, to: dest)) != nil else { return nil }
        thumbCache.removeObject(forKey: url.path as NSString)
        reload()
        return dest
    }

    // MARK: Tạo PDF

    /// Ảnh → PDF mới (kèm OCR, tự đặt tên theo nội dung). Trả về đường dẫn file.
    func create(images: [UIImage], options: PDFOptions, autoName: Bool, folder: URL?, filters: [ScanFilter]? = nil) async -> URL? {
        guard !images.isEmpty else { return nil }
        begin("Đang tạo PDF…")
        defer { busy = false }
        let url = uniqueURL(defaultName(), in: folder)
        let title = url.deletingPathExtension().lastPathComponent
        let n = images.count
        let text: String? = await Task.detached(priority: .userInitiated) { [weak self] in
            try? PDFMaker.make(images: images, options: options, title: title, to: url, filters: filters) { i in
                self?.report(options.ocr ? "Đang xử lý & nhận dạng chữ trang \(i)/\(n)…" : "Đang xử lý trang \(i)/\(n)…")
            }
        }.value
        guard let text else { reload(); return nil }
        var final = url
        if autoName, options.ocr, let t = OCR.title(from: text), let u = rename(url, to: t) { final = u }
        reload()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        return final
    }

    /// CCCD / thẻ: 2 mặt trên 1 trang A4, đúng kích thước thật.
    func createIDCard(images: [UIImage], folder: URL?) async -> URL? {
        guard !images.isEmpty else { return nil }
        begin("Đang ghép CCCD…")
        defer { busy = false }
        let f = DateFormatter()
        f.dateFormat = "dd-MM-yyyy HH.mm"
        let url = uniqueURL("CCCD " + f.string(from: Date()), in: folder)
        var opts = currentOptions()
        opts.quality = .high
        let o = opts
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            (try? PDFMaker.makeIDCards(images: images, options: o, title: url.deletingPathExtension().lastPathComponent, to: url)) != nil
        }.value
        reload()
        if ok { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        return ok ? url : nil
    }

    /// Thêm trang vào cuối một PDF có sẵn.
    func append(images: [UIImage], to url: URL, options: PDFOptions, password: String?) async -> Bool {
        guard !images.isEmpty else { return false }
        begin("Đang thêm trang…")
        defer { busy = false }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        let n = images.count
        let ok = await Task.detached(priority: .userInitiated) { [weak self] () -> Bool in
            do {
                try PDFMaker.make(images: images, options: options, title: "", to: tmp) { i in
                    self?.report("Đang thêm trang \(i)/\(n)…")
                }
                guard let doc = PDFStore.open(url, password: password), let add = PDFDocument(url: tmp) else { return false }
                for i in 0..<add.pageCount {
                    if let p = add.page(at: i) { doc.insert(p, at: doc.pageCount) }
                }
                return PDFStore.save(doc, to: url, password: password)
            } catch { return false }
        }.value
        try? FileManager.default.removeItem(at: tmp)
        reload()
        return ok
    }

    /// Nhập PDF/ảnh từ app Tệp hoặc "Mở bằng". Ảnh được gộp thành 1 PDF.
    func importFiles(_ urls: [URL], folder: URL?) async -> URL? {
        var images: [UIImage] = []
        var last: URL?
        begin("Đang nhập tệp…")
        for u in urls {
            let access = u.startAccessingSecurityScopedResource()
            if u.pathExtension.lowercased() == "pdf" {
                if u.path.hasPrefix(root.standardizedFileURL.path) && !u.path.contains("/Inbox/") {
                    last = u
                } else {
                    let dest = uniqueURL(u.deletingPathExtension().lastPathComponent, in: folder)
                    if (try? FileManager.default.copyItem(at: u, to: dest)) != nil { last = dest }
                }
            } else if let data = try? Data(contentsOf: u), let img = UIImage(data: data) {
                images.append(img)
            }
            if access { u.stopAccessingSecurityScopedResource() }
            if u.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: u) }
        }
        busy = false
        reload()
        if !images.isEmpty, let made = await create(images: images, options: currentOptions(), autoName: autoNameEnabled(), folder: folder) {
            last = made
        }
        return last
    }

    // MARK: Nén / OCR / mật khẩu

    /// Nén PDF thành file mới theo mức chất lượng. Trả về (file mới, dung lượng trước, sau).
    func compress(_ url: URL, password: String?, quality: PDFQuality) async -> (URL, Int64, Int64)? {
        begin("Đang nén PDF…")
        defer { busy = false }
        let dest = uniqueURL(url.deletingPathExtension().lastPathComponent + " (nén)", in: url.deletingLastPathComponent())
        let before = fileSize(url)
        let ok = await Task.detached(priority: .userInitiated) { [weak self] () -> Bool in
            let hasText = PDFStore.hasText(url, password: password)
            return PDFStore.rebuild(url, password: password, quality: quality, ocr: hasText, to: dest) { i, n in
                self?.report("Đang nén trang \(i)/\(n)…")
            }
        }.value
        reload()
        guard ok else { return nil }
        return (dest, before, fileSize(dest))
    }

    /// Nén cho tới khi dưới target byte. Trả về (file mới, trước, sau, có đạt không).
    func compress(_ url: URL, password: String?, target: Int64) async -> (URL, Int64, Int64, Bool)? {
        begin("Đang nén PDF…")
        defer { busy = false }
        let dest = uniqueURL(url.deletingPathExtension().lastPathComponent + " (nén)", in: url.deletingLastPathComponent())
        let before = fileSize(url)
        let ladder: [(CGFloat, CGFloat)] = [(2200, 0.72), (1800, 0.62), (1500, 0.52), (1300, 0.44),
                                            (1100, 0.38), (950, 0.32), (800, 0.27), (650, 0.22)]
        let ok = await Task.detached(priority: .userInitiated) { [weak self] () -> Bool in
            let hasText = PDFStore.hasText(url, password: password)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            defer { try? FileManager.default.removeItem(at: tmp) }
            var chosen = ladder[ladder.count - 1]
            for (k, step) in ladder.enumerated() {
                self?.report("Đang thử mức nén \(k + 1)/\(ladder.count)…")
                guard PDFStore.rebuild(url, password: password, quality: .medium, ocr: false, to: tmp,
                                       maxSide: step.0, jpeg: step.1) else { return false }
                let size = Int64((try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                if size <= target { chosen = step; break }
            }
            self?.report(hasText ? "Đang giữ lại lớp chữ…" : "Đang lưu…")
            return PDFStore.rebuild(url, password: password, quality: .medium, ocr: hasText, to: dest,
                                    maxSide: chosen.0, jpeg: chosen.1)
        }.value
        reload()
        guard ok else { return nil }
        let after = fileSize(dest)
        return (dest, before, after, after <= target)
    }

    private func fileSize(_ u: URL) -> Int64 {
        Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Nhận dạng chữ cho PDF chưa có chữ (ghi đè file hiện tại).
    func ocrInPlace(_ url: URL, password: String?) async -> Bool {
        begin("Đang nhận dạng chữ…")
        defer { busy = false }
        let ok = await Task.detached(priority: .userInitiated) { [weak self] () -> Bool in
            PDFStore.rebuild(url, password: password, quality: .high, ocr: true, to: url) { i, n in
                self?.report("Đang nhận dạng chữ trang \(i)/\(n)…")
            }
        }.value
        reload()
        return ok
    }

    /// Đặt / đổi / gỡ mật khẩu (new = nil để gỡ).
    func setPassword(_ url: URL, current: String?, new: String?) -> Bool {
        guard let d = PDFStore.open(url, password: current) else { return false }
        let ok = PDFStore.save(d, to: url, password: new)
        reload()
        return ok
    }

    // MARK: Tách trang / xuất ảnh

    /// Tách các trang đã chọn ra PDF mới.
    func extract(_ url: URL, password: String?, pages: [Int]) -> URL? {
        guard let d = PDFStore.open(url, password: password) else { return nil }
        let out = PDFDocument()
        for i in pages.sorted() {
            if let p = d.page(at: i) { out.insert(p, at: out.pageCount) }
        }
        guard out.pageCount > 0 else { return nil }
        let dest = uniqueURL(url.deletingPathExtension().lastPathComponent + " (trang " + rangeLabel(pages) + ")",
                             in: url.deletingLastPathComponent())
        let ok = PDFStore.save(out, to: dest, password: password)
        reload()
        return ok ? dest : nil
    }

    /// Xuất các trang ra ảnh JPG (file tạm để chia sẻ / lưu vào Ảnh).
    func exportImages(_ url: URL, password: String?, pages: [Int]) async -> [URL] {
        begin("Đang xuất ảnh…")
        defer { busy = false }
        let name = url.deletingPathExtension().lastPathComponent
        return await Task.detached(priority: .userInitiated) { [weak self] () -> [URL] in
            guard let d = PDFStore.open(url, password: password) else { return [] }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jpg-" + UUID().uuidString)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var out: [URL] = []
            let list = pages.sorted()
            for (k, i) in list.enumerated() {
                self?.report("Đang xuất ảnh \(k + 1)/\(list.count)…")
                autoreleasepool {
                    guard let p = d.page(at: i) else { return }
                    let img = PDFMaker.pageImage(p, maxSide: 2400)
                    let u = dir.appendingPathComponent("\(name) - trang \(i + 1).jpg")
                    if let data = img.jpegData(compressionQuality: 0.88), (try? data.write(to: u)) != nil { out.append(u) }
                }
            }
            return out
        }.value
    }

    // MARK: Ký tên / chữ mờ / ghi chú (vẽ đè lên trang, giữ nguyên chữ và nét vector)

    func stamp(_ url: URL, password: String?, copySuffix: String?, status: String,
               draw: @escaping (Int, CGContext, CGSize) -> Void) async -> URL? {
        begin(status)
        defer { busy = false }
        let dest = copySuffix.map { uniqueURL(url.deletingPathExtension().lastPathComponent + " (\($0))", in: url.deletingLastPathComponent()) } ?? url
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            PDFStore.stamp(url, password: password, to: dest, draw: draw)
        }.value
        reload()
        return ok ? dest : nil
    }

    // MARK: Khác

    func rename(_ url: URL, to name: String) -> URL? {
        let dest = uniqueURL(name, in: url.deletingLastPathComponent(), excluding: url)
        if sameFile(dest, url) { return url }
        do {
            try FileManager.default.moveItem(at: url, to: dest)
            thumbCache.removeObject(forKey: url.path as NSString)
            reload()
            return dest
        } catch { return nil }
    }

    func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        thumbCache.removeObject(forKey: url.path as NSString)
        reload()
    }

    /// Gộp nhiều PDF thành một file mới (bỏ qua file có mật khẩu).
    func merge(_ urls: [URL], into folder: URL?) -> URL? {
        let out = PDFDocument()
        for u in urls {
            guard let d = PDFStore.open(u, password: nil) else { continue }
            for i in 0..<d.pageCount { if let p = d.page(at: i) { out.insert(p, at: out.pageCount) } }
        }
        guard out.pageCount > 0 else { return nil }
        let dest = uniqueURL("Gộp " + defaultName().replacingOccurrences(of: "Scan ", with: ""), in: folder)
        let ok = PDFStore.save(out, to: dest)
        reload()
        return ok ? dest : nil
    }
}

/// "1-3, 5" từ danh sách chỉ số trang (bắt đầu từ 0).
func rangeLabel(_ pages: [Int]) -> String {
    let s = pages.sorted().map { $0 + 1 }
    var parts: [String] = []
    var i = 0
    while i < s.count {
        var j = i
        while j + 1 < s.count, s[j + 1] == s[j] + 1 { j += 1 }
        parts.append(j > i ? "\(s[i])-\(s[j])" : "\(s[i])")
        i = j + 1
    }
    return parts.joined(separator: ", ")
}

enum PDFStore {
    /// Mở PDF, tự mở khoá nếu có mật khẩu.
    static func open(_ url: URL, password: String?) -> PDFDocument? {
        guard let d = PDFDocument(url: url) else { return nil }
        if d.isLocked {
            guard let p = password, d.unlock(withPassword: p) else { return nil }
        }
        return d
    }

    static func hasText(_ url: URL, password: String?) -> Bool {
        !(open(url, password: password)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func place(_ tmp: URL, at url: URL) -> Bool {
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
            thumbCache.removeObject(forKey: url.path as NSString)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    /// Ghi ra file tạm rồi thay thế, tránh hỏng file khi lỗi giữa chừng.
    static func save(_ doc: PDFDocument, to url: URL, password: String? = nil) -> Bool {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        var opts: [PDFDocumentWriteOption: Any] = [:]
        if let p = password, !p.isEmpty {
            opts[.userPasswordOption] = p
            opts[.ownerPasswordOption] = p
        }
        guard doc.write(to: tmp, withOptions: opts.isEmpty ? nil : opts) else { return false }
        return place(tmp, at: url)
    }

    /// Đưa file tạm về đích, đặt lại mật khẩu nếu có.
    private static func finish(_ tmp: URL, to dest: URL, password: String?) -> Bool {
        if let p = password, !p.isEmpty {
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard let out = PDFDocument(url: tmp) else { return false }
            return save(out, to: dest, password: p)
        }
        return place(tmp, at: dest)
    }

    /// Vẽ lại toàn bộ trang thành ảnh (nén / nhận dạng chữ), giữ nguyên mật khẩu.
    static func rebuild(_ src: URL, password: String?, quality: PDFQuality, ocr: Bool, to dest: URL,
                        maxSide: CGFloat? = nil, jpeg: CGFloat? = nil,
                        progress: ((Int, Int) -> Void)? = nil) -> Bool {
        guard let doc = open(src, password: password), doc.pageCount > 0 else { return false }
        let n = doc.pageCount
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        let opts = PDFOptions(filter: .color, pageSize: .fit, quality: quality, ocr: ocr, maxSide: maxSide, jpeg: jpeg)
        do {
            try PDFMaker.make(count: n, image: { i in
                doc.page(at: i).map { PDFMaker.pageImage($0, maxSide: opts.side) }
            }, options: opts, title: dest.deletingPathExtension().lastPathComponent, to: tmp) { i in
                progress?(i, n)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
        return finish(tmp, to: dest, password: password)
    }

    /// Chép nguyên trang (giữ chữ, nét vector) rồi vẽ thêm lên trên.
    /// draw nhận (chỉ số trang, context gốc trên-trái, kích thước trang).
    static func stamp(_ src: URL, password: String?, to dest: URL,
                      draw: (Int, CGContext, CGSize) -> Void) -> Bool {
        guard let doc = open(src, password: password), doc.pageCount > 0 else { return false }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        let fmt = UIGraphicsPDFRendererFormat()
        fmt.documentInfo = [kCGPDFContextCreator as String: "Quét PDF"]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842), format: fmt)
        do {
            try renderer.writePDF(to: tmp) { ctx in
                for i in 0..<doc.pageCount {
                    autoreleasepool {
                        guard let p = doc.page(at: i) else { return }
                        let size = rotatedSize(p)
                        ctx.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
                        let cg = ctx.cgContext
                        cg.saveGState()
                        cg.translateBy(x: 0, y: size.height)
                        cg.scaleBy(x: 1, y: -1)
                        p.transform(cg, for: .mediaBox)
                        p.draw(with: .mediaBox, to: cg)
                        cg.restoreGState()
                        cg.saveGState()
                        draw(i, cg, size)
                        cg.restoreGState()
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
        return finish(tmp, to: dest, password: password)
    }
}

let thumbCache: NSCache<NSString, UIImage> = {
    let c = NSCache<NSString, UIImage>()
    c.countLimit = 300
    return c
}()

struct PDFThumb: View {
    let doc: PDFDoc
    var side: CGFloat = 54
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous).fill(Color.gray.opacity(0.15))
            if doc.locked {
                Image(systemName: "lock.doc.fill").font(.title2).foregroundColor(.secondary)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "doc.text").foregroundColor(.secondary)
            }
        }
        .frame(width: side, height: side * 1.3)
        .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous).stroke(Color.gray.opacity(0.25), lineWidth: 0.5))
        .task(id: doc) {
            if doc.locked { return }
            let key = doc.url.path as NSString
            if let c = thumbCache.object(forKey: key) { image = c; return }
            let url = doc.url
            let s = CGSize(width: side * 3, height: side * 3.9)
            let img = await Task.detached { PDFDocument(url: url)?.page(at: 0)?.thumbnail(of: s, for: .mediaBox) }.value
            if let img { thumbCache.setObject(img, forKey: key); image = img }
        }
    }
}

// MARK: - Camera quét tài liệu (tự nhận viền, cắt, làm phẳng)

struct DocumentScanner: UIViewControllerRepresentable {
    var onFinish: ([UIImage]) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScanner
        init(_ p: DocumentScanner) { parent = p }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            var imgs: [UIImage] = []
            for i in 0..<scan.pageCount { imgs.append(scan.imageOfPage(at: i)) }
            parent.onFinish(imgs)
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            parent.onCancel()
        }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            parent.onCancel()
        }
    }
}

/// Tải ảnh từ PhotosPicker, giữ đúng thứ tự đã chọn.
func loadImages(_ items: [PhotosPickerItem]) async -> [UIImage] {
    var out: [UIImage] = []
    for it in items {
        if let data = try? await it.loadTransferable(type: Data.self), let img = UIImage(data: data) {
            out.append(img)
        }
    }
    return out
}

// MARK: - Xem PDF

final class PDFController: ObservableObject {
    weak var view: PDFView?
    @Published var results: [PDFSelection] = []
    @Published var index = 0
    @Published var searched = false

    var currentIndex: Int? {
        guard let v = view, let d = v.document, let p = v.currentPage else { return nil }
        let i = d.index(for: p)
        return i == NSNotFound ? nil : i
    }

    func search(_ q: String) {
        guard let v = view, let d = v.document else { return }
        let s = q.trimmingCharacters(in: .whitespacesAndNewlines)
        results = s.isEmpty ? [] : d.findString(s, withOptions: [.caseInsensitive, .diacriticInsensitive])
        searched = !s.isEmpty
        v.highlightedSelections = results.isEmpty ? nil : results
        index = 0
        show()
    }

    func step(_ d: Int) {
        guard !results.isEmpty else { return }
        index = (index + d + results.count) % results.count
        show()
    }

    private func show() {
        guard let v = view, index < results.count else { return }
        let sel = results[index]
        v.setCurrentSelection(sel, animate: true)
        v.go(to: sel)
    }

    func clear() {
        results = []
        searched = false
        view?.highlightedSelections = nil
        view?.clearSelection()
    }
}

struct PDFKitView: UIViewRepresentable {
    let url: URL
    let password: String?
    let controller: PDFController

    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.pageShadowsEnabled = true
        v.backgroundColor = .secondarySystemBackground
        v.document = PDFStore.open(url, password: password)
        controller.view = v
        return v
    }

    func updateUIView(_ v: PDFView, context: Context) {
        controller.view = v
    }
}

struct BusyHUD: View {
    var text: String
    var body: some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text(text).font(.subheadline.weight(.semibold))
            }
            .padding(28)
            .glassBackground(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
    }
}

func authenticate(_ reason: String) async -> Bool {
    let ctx = LAContext()
    var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return false }
    return (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
}
