import SwiftUI
import PDFKit
import PhotosUI
import VisionKit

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
    let date: Date
    let size: Int64
    let pages: Int
}

struct ShareItem: Identifiable {
    let url: URL
    var id: URL { url }
}

@MainActor
final class DocStore: ObservableObject {
    @Published var docs: [PDFDoc] = []
    @Published var busy = false

    let folder: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    init() { reload() }

    func reload() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        docs = urls.filter { $0.pathExtension.lowercased() == "pdf" }.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return PDFDoc(url: u,
                          date: v?.contentModificationDate ?? Date(),
                          size: Int64(v?.fileSize ?? 0),
                          pages: PDFDocument(url: u)?.pageCount ?? 0)
        }
        .sorted { $0.date > $1.date }
    }

    func doc(for url: URL) -> PDFDoc? { docs.first { $0.url.standardizedFileURL == url.standardizedFileURL } }

    func defaultName() -> String {
        let f = DateFormatter()
        f.dateFormat = "dd-MM-yyyy HH.mm"
        return "Scan " + f.string(from: Date())
    }

    private func cleaned(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let s = name.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? defaultName() : s
    }

    func uniqueURL(_ base: String, excluding: URL? = nil) -> URL {
        let b = cleaned(base)
        var url = folder.appendingPathComponent(b).appendingPathExtension("pdf")
        var i = 2
        while FileManager.default.fileExists(atPath: url.path), url.standardizedFileURL != excluding?.standardizedFileURL {
            url = folder.appendingPathComponent("\(b) (\(i))").appendingPathExtension("pdf")
            i += 1
        }
        return url
    }

    /// Ảnh → PDF mới. Trả về đường dẫn file.
    func create(images: [UIImage], options: PDFOptions) async -> URL? {
        guard !images.isEmpty else { return nil }
        busy = true
        defer { busy = false }
        let url = uniqueURL(defaultName())
        let title = url.deletingPathExtension().lastPathComponent
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            do { try PDFMaker.make(images: images, options: options, title: title, to: url); return true }
            catch { return false }
        }.value
        reload()
        return ok ? url : nil
    }

    /// Thêm trang vào cuối một PDF có sẵn.
    func append(images: [UIImage], to url: URL, options: PDFOptions) async -> Bool {
        guard !images.isEmpty else { return false }
        busy = true
        defer { busy = false }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            do {
                try PDFMaker.make(images: images, options: options, title: "", to: tmp)
                guard let doc = PDFDocument(url: url), let add = PDFDocument(url: tmp) else { return false }
                for i in 0..<add.pageCount {
                    if let p = add.page(at: i) { doc.insert(p, at: doc.pageCount) }
                }
                return PDFStore.save(doc, to: url)
            } catch { return false }
        }.value
        try? FileManager.default.removeItem(at: tmp)
        reload()
        return ok
    }

    func rename(_ url: URL, to name: String) -> URL? {
        let dest = uniqueURL(name, excluding: url)
        if dest.standardizedFileURL == url.standardizedFileURL { return url }
        do {
            try FileManager.default.moveItem(at: url, to: dest)
            reload()
            return dest
        } catch { return nil }
    }

    func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        thumbCache.removeObject(forKey: url.path as NSString)
        reload()
    }

    /// Gộp nhiều PDF thành một file mới.
    func merge(_ urls: [URL]) -> URL? {
        let out = PDFDocument()
        for u in urls {
            guard let d = PDFDocument(url: u) else { continue }
            for i in 0..<d.pageCount { if let p = d.page(at: i) { out.insert(p, at: out.pageCount) } }
        }
        guard out.pageCount > 0 else { return nil }
        let dest = uniqueURL("Gộp " + defaultName().replacingOccurrences(of: "Scan ", with: ""))
        let ok = PDFStore.save(out, to: dest)
        reload()
        return ok ? dest : nil
    }
}

enum PDFStore {
    /// Ghi ra file tạm rồi thay thế, tránh hỏng file khi lỗi giữa chừng.
    static func save(_ doc: PDFDocument, to url: URL) -> Bool {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        guard doc.write(to: tmp) else { return false }
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            thumbCache.removeObject(forKey: url.path as NSString)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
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
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "doc.text").foregroundColor(.secondary)
            }
        }
        .frame(width: side, height: side * 1.3)
        .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous).stroke(Color.gray.opacity(0.25), lineWidth: 0.5))
        .task(id: doc) {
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
    var currentIndex: Int? {
        guard let v = view, let d = v.document, let p = v.currentPage else { return nil }
        let i = d.index(for: p)
        return i == NSNotFound ? nil : i
    }
}

struct PDFKitView: UIViewRepresentable {
    let url: URL
    let controller: PDFController

    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.pageShadowsEnabled = true
        v.backgroundColor = .secondarySystemBackground
        v.document = PDFDocument(url: url)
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
