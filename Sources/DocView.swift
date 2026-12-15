import SwiftUI
import PhotosUI
import PDFKit

// MARK: - Xem / sửa một PDF

struct DocView: View {
    @EnvironmentObject var store: DocStore
    @EnvironmentObject var nav: Nav
    @Environment(\.dismiss) private var dismiss

    @State private var url: URL
    @State private var token = 0
    @StateObject private var pdf = PDFController()
    @State private var password: String?
    @State private var needsPassword = false
    @State private var showScanner = false
    @State private var showPicker = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var confirmOCR = false
    @State private var share: ShareItem?
    @State private var shareFiles: ShareFiles?
    @State private var textItem: TextItem?
    @State private var showOrganizer = false
    @State private var showPassword = false
    @State private var showSign = false
    @State private var showAnnotate = false
    @State private var showWatermark = false
    @State private var pickMode: PickMode?
    @State private var askFolder = false
    @State private var folderName = ""
    @State private var startPage = 0
    @State private var searching = false
    @State private var query = ""
    @State private var message: String?

    init(doc: PDFDoc) { _url = State(initialValue: doc.url) }

    private var info: PDFDoc? { store.doc(for: url) }

    private let targets: [(String, Int64)] = [("Dưới 500 KB", 500_000), ("Dưới 1 MB", 1_000_000),
                                              ("Dưới 2 MB", 2_000_000), ("Dưới 5 MB", 5_000_000)]

    var body: some View {
        Group {
            if needsPassword {
                UnlockView { pw in
                    guard PDFStore.open(url, password: pw) != nil else { return false }
                    password = pw
                    needsPassword = false
                    token += 1
                    return true
                }
            } else {
                PDFKitView(url: url, password: password, controller: pdf)
                    .id(token)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .onAppear {
            if password == nil, PDFDocument(url: url)?.isLocked == true { needsPassword = true }
        }
        .navigationTitle(url.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { withAnimation { searching.toggle() }; if !searching { query = ""; pdf.clear() } } label: {
                    Image(systemName: "magnifyingglass")
                }
                .disabled(needsPassword)
                Button { share = ShareItem(url: url) } label: { Image(systemName: "square.and.arrow.up") }
                menu
            }
        }
        .safeAreaInset(edge: .top) { if searching && !needsPassword { searchBar } }
        .safeAreaInset(edge: .bottom) {
            if let d = info, !needsPassword {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        if d.locked { Image(systemName: "lock.fill").foregroundColor(.orange) }
                        Text("\(d.pages) trang · \(fmtSize(d.size))")
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassBackground(Capsule())
                    Button { begin { showSign = true } } label: {
                        Label("Ký", systemImage: "signature").font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .glassBackground(Capsule(), tint: .accentColor.opacity(0.25))
                    Button { begin { showAnnotate = true } } label: {
                        Label("Ghi chú", systemImage: "pencil.tip.crop.circle").font(.caption.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .glassBackground(Capsule(), tint: .accentColor.opacity(0.25))
                }
                .padding(.bottom, 8)
            }
        }
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScanner(onFinish: { imgs in
                showScanner = false
                Task { await add(imgs) }
            }, onCancel: { showScanner = false })
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $showPicker, selection: $pickerItems, maxSelectionCount: nil,
                      selectionBehavior: .ordered, matching: .images)
        .onChange(of: pickerItems) { items in
            guard !items.isEmpty else { return }
            pickerItems = []
            Task {
                store.status = "Đang tải ảnh…"
                store.busy = true
                let imgs = await loadImages(items)
                store.busy = false
                await add(imgs)
            }
        }
        .alert("Đổi tên", isPresented: $renaming) {
            TextField("Tên tài liệu", text: $newName)
            Button("Lưu") {
                if let u = store.rename(url, to: newName) { url = u } else { message = "Không đổi tên được." }
            }
            Button("Huỷ", role: .cancel) {}
        }
        .alert("Thư mục mới", isPresented: $askFolder) {
            TextField("Tên thư mục", text: $folderName)
            Button("Tạo và chuyển vào") {
                if let f = store.createFolder(folderName), let u = store.move(url, to: f) { url = u; token += 1 }
                folderName = ""
            }
            Button("Huỷ", role: .cancel) { folderName = "" }
        }
        .confirmationDialog("Xoá tài liệu này?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Xoá", role: .destructive) { store.delete(url); dismiss() }
        }
        .confirmationDialog("PDF này chưa có chữ. Nhận dạng chữ ngay trên máy?", isPresented: $confirmOCR, titleVisibility: .visible) {
            Button("Nhận dạng chữ") { runOCR() }
        } message: {
            Text("Các trang sẽ được vẽ lại kèm lớp chữ để tìm kiếm và sao chép được.")
        }
        .sheet(item: $share) { ShareSheet(items: [$0.url]) }
        .sheet(item: $shareFiles) { ShareSheet(items: $0.urls) }
        .sheet(item: $textItem) { TextSheet(text: $0.text) }
        .sheet(isPresented: $showOrganizer) {
            PageOrganizer(url: url, password: password) { token += 1 }
        }
        .sheet(isPresented: $showPassword) {
            PasswordSheet { pw in
                if store.setPassword(url, current: password, new: pw) { password = pw; token += 1; message = "Đã đặt mật khẩu cho PDF." }
                else { message = "Không đặt được mật khẩu." }
            }
        }
        .sheet(isPresented: $showSign) {
            SignPlaceSheet(url: url, password: password, startPage: startPage) { done($0, "Đã ký") }
        }
        .sheet(isPresented: $showAnnotate) {
            AnnotateSheet(url: url, password: password, startPage: startPage) { done($0, "Đã lưu ghi chú") }
        }
        .sheet(isPresented: $showWatermark) {
            WatermarkSheet(url: url, password: password) { done($0, "Đã đóng dấu chữ mờ") }
        }
        .sheet(item: $pickMode) { mode in
            PagePicker(url: url, password: password, mode: mode) { pages in
                if mode == .split {
                    if let u = store.extract(url, password: password, pages: pages), let d = store.doc(for: u) {
                        nav.path.append(d)
                    } else {
                        message = "Không tách được trang."
                    }
                } else {
                    Task {
                        let files = await store.exportImages(url, password: password, pages: pages)
                        if files.isEmpty { message = "Không xuất được ảnh." }
                        else {
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            shareFiles = ShareFiles(urls: files)
                        }
                    }
                }
            }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private var menu: some View {
        Menu {
            Section {
                Button { showScanner = true } label: { Label("Quét thêm trang", systemImage: "doc.viewfinder") }
                Button { showPicker = true } label: { Label("Thêm trang từ Ảnh", systemImage: "photo") }
            }
            Section {
                Button { begin { showSign = true } } label: { Label("Ký tên", systemImage: "signature") }
                Button { begin { showAnnotate = true } } label: { Label("Ghi chú / vẽ / thêm chữ", systemImage: "pencil.tip.crop.circle") }
                Button { showWatermark = true } label: { Label("Đóng dấu chữ mờ", systemImage: "seal") }
            }
            Section {
                Button { showOrganizer = true } label: { Label("Sắp xếp / xoay / xoá trang", systemImage: "square.grid.2x2") }
                Button { rotateCurrent() } label: { Label("Xoay trang đang xem", systemImage: "rotate.right") }
                Button(role: .destructive) { deleteCurrent() } label: { Label("Xoá trang đang xem", systemImage: "minus.square") }
                Button { pickMode = .split } label: { Label("Tách trang ra PDF mới", systemImage: "scissors") }
                Button { pickMode = .images } label: { Label("Xuất ảnh JPG", systemImage: "photo.on.rectangle") }
            }
            Section {
                Button { openText() } label: { Label("Văn bản trong PDF (OCR)", systemImage: "text.viewfinder") }
                Menu {
                    Section("Theo dung lượng") {
                        ForEach(targets, id: \.1) { t in
                            Button(t.0) { compress(target: t.1, label: t.0) }
                        }
                    }
                    Section("Theo chất lượng") {
                        ForEach(PDFQuality.allCases) { q in
                            Button(q.title) { compress(q) }
                        }
                    }
                } label: { Label("Nén PDF", systemImage: "arrow.down.right.and.arrow.up.left") }
                Button { printDoc() } label: { Label("In", systemImage: "printer") }
            }
            Section {
                MoveMenu(url: url, onMoved: { url = $0; token += 1 }, onNewFolder: { askFolder = true })
                Button { showPassword = true } label: {
                    Label(info?.locked == true ? "Đổi mật khẩu" : "Đặt mật khẩu", systemImage: "lock")
                }
                if info?.locked == true {
                    Button {
                        if store.setPassword(url, current: password, new: nil) { password = nil; token += 1; message = "Đã gỡ mật khẩu." }
                        else { message = "Không gỡ được mật khẩu." }
                    } label: { Label("Gỡ mật khẩu", systemImage: "lock.open") }
                }
                Button { newName = url.deletingPathExtension().lastPathComponent; renaming = true } label: {
                    Label("Đổi tên", systemImage: "pencil")
                }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Xoá tài liệu", systemImage: "trash") }
            }
        } label: { Image(systemName: "ellipsis.circle") }
        .disabled(needsPassword)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("Tìm chữ trong PDF", text: $query)
                .submitLabel(.search)
                .onSubmit { pdf.search(query) }
            if !pdf.results.isEmpty {
                Text("\(pdf.index + 1)/\(pdf.results.count)").font(.caption.monospacedDigit()).foregroundColor(.secondary)
                Button { pdf.step(-1) } label: { Image(systemName: "chevron.up") }
                Button { pdf.step(1) } label: { Image(systemName: "chevron.down") }
            } else if pdf.searched {
                Text("Không thấy").font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassBackground(Capsule())
        .padding(.horizontal).padding(.top, 4)
    }

    /// Ghi nhớ trang đang xem rồi mở công cụ.
    private func begin(_ open: () -> Void) {
        startPage = pdf.currentIndex ?? 0
        open()
    }

    /// Sau khi ký / ghi chú / đóng dấu: mở file kết quả.
    private func done(_ u: URL, _ what: String) {
        if sameFile(u, url) {
            token += 1
        } else {
            url = u
            token += 1
            message = "\(what) vào bản sao \"\(u.deletingPathExtension().lastPathComponent)\". Bản gốc vẫn giữ nguyên."
        }
    }

    private func add(_ imgs: [UIImage]) async {
        guard !imgs.isEmpty else { return }
        if await store.append(images: imgs, to: url, options: currentOptions(), password: password) { token += 1 }
        else { message = "Không thêm được trang." }
    }

    private func rotateCurrent() {
        guard let v = pdf.view, let doc = v.document, let page = v.currentPage else { return }
        page.rotation = (page.rotation + 90) % 360
        if PDFStore.save(doc, to: url, password: password) { store.reload(); v.layoutDocumentView() }
    }

    private func deleteCurrent() {
        guard let v = pdf.view, let doc = v.document, let i = pdf.currentIndex else { return }
        if doc.pageCount <= 1 { confirmDelete = true; return }
        doc.removePage(at: i)
        if PDFStore.save(doc, to: url, password: password) { store.reload(); token += 1 }
    }

    private func openText() {
        guard let d = PDFStore.open(url, password: password) else { return }
        let s = (d.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { confirmOCR = true } else { textItem = TextItem(text: s) }
    }

    private func runOCR() {
        Task {
            if await store.ocrInPlace(url, password: password) {
                token += 1
                openText()
            } else {
                message = "Không nhận dạng được chữ."
            }
        }
    }

    private func compress(_ q: PDFQuality) {
        Task {
            if let r = await store.compress(url, password: password, quality: q) {
                message = "Đã tạo bản nén \"\(r.0.deletingPathExtension().lastPathComponent)\": \(fmtSize(r.1)) → \(fmtSize(r.2))"
            } else {
                message = "Không nén được PDF."
            }
        }
    }

    private func compress(target: Int64, label: String) {
        let current = info?.size ?? 0
        if current > 0 && current <= target {
            message = "File đang là \(fmtSize(current)), đã \(label.lowercased()) rồi."
            return
        }
        Task {
            if let r = await store.compress(url, password: password, target: target) {
                let name = r.0.deletingPathExtension().lastPathComponent
                message = r.3
                    ? "Đã tạo bản nén \"\(name)\": \(fmtSize(r.1)) → \(fmtSize(r.2))"
                    : "Không xuống được \(label.lowercased()) mà vẫn đọc được. Đã tạo bản nhỏ nhất có thể \"\(name)\": \(fmtSize(r.2)). Thử tách bớt trang nếu cần."
            } else {
                message = "Không nén được PDF."
            }
        }
    }

    private func printDoc() {
        let c = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = url.deletingPathExtension().lastPathComponent
        c.printInfo = info
        if password != nil, let data = PDFStore.open(url, password: password)?.dataRepresentation() {
            c.printingItem = data
        } else {
            c.printingItem = url
        }
        c.present(animated: true)
    }
}
