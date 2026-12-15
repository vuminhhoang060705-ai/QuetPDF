import SwiftUI
import PhotosUI
import PDFKit
import VisionKit
import UniformTypeIdentifiers

@main
struct QuetPDFApp: App {
    @StateObject private var store = DocStore()

    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(store)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var store: DocStore
    @Environment(\.scenePhase) private var phase
    @AppStorage("lockEnabled") private var lockEnabled = false
    @State private var unlocked = false

    var body: some View {
        ZStack {
            HomeView()
            if lockEnabled && !unlocked {
                LockView { withAnimation { unlocked = true } }
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .onChange(of: phase) { p in
            if p == .background { unlocked = false }
            if p == .active { store.reload() }
        }
    }
}

// MARK: - Màn hình chính

struct HomeView: View {
    @EnvironmentObject var store: DocStore
    @AppStorage("filter") private var filterRaw = ScanFilter.enhanced.rawValue
    @AppStorage("pageSize") private var sizeRaw = PageSize.a4.rawValue
    @AppStorage("quality") private var qualityRaw = PDFQuality.medium.rawValue
    @AppStorage("autoShare") private var autoShare = false
    @AppStorage("ocr") private var ocr = true
    @AppStorage("sort") private var sortRaw = DocSort.date.rawValue

    @State private var path: [PDFDoc] = []
    @State private var showScanner = false
    @State private var showPicker = false
    @State private var showImporter = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var share: ShareItem?
    @State private var showSettings = false
    @State private var search = ""
    @State private var message: String?
    @State private var selecting = false
    @State private var selected: [URL] = []

    private var shown: [PDFDoc] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let list = q.isEmpty ? store.docs : store.docs.filter { $0.name.localizedCaseInsensitiveContains(q) }
        switch DocSort(rawValue: sortRaw) ?? .date {
        case .date: return list
        case .name: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size: return list.sorted { $0.size > $1.size }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section { actionCard }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)

                Section {
                    if shown.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "doc.viewfinder").font(.system(size: 40)).foregroundColor(.secondary)
                            Text(search.isEmpty ? "Chưa có tài liệu nào" : "Không tìm thấy")
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 30)
                        .listRowBackground(Color.clear)
                    }
                    ForEach(shown) { doc in row(doc) }
                } header: {
                    HStack {
                        Text("Tài liệu (\(store.docs.count)) · \(fmtSize(store.totalSize))")
                        Spacer()
                        if store.docs.count > 1 {
                            Button(selecting ? "Xong" : "Gộp PDF") {
                                selecting.toggle(); selected = []
                            }
                            .font(.footnote.weight(.semibold))
                            .textCase(nil)
                        }
                    }
                }
            }
            .navigationTitle("Quét PDF")
            .searchable(text: $search, prompt: "Tìm tài liệu")
            .refreshable { store.reload() }
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Menu {
                        Picker("Sắp xếp", selection: $sortRaw) {
                            ForEach(DocSort.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                    } label: { Image(systemName: "arrow.up.arrow.down") }
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .navigationDestination(for: PDFDoc.self) { DocView(doc: $0) }
            .safeAreaInset(edge: .bottom) {
                if selecting { mergeBar }
            }
        }
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScanner(onFinish: { imgs in
                showScanner = false
                Task { await export(imgs) }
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
                await export(imgs)
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await importURLs(urls) } }
        }
        .onOpenURL { u in Task { await importURLs([u]) } }
        .sheet(item: $share) { ShareSheet(items: [$0.url]) }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .overlay { if store.busy { BusyHUD(text: store.status) } }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .onAppear { store.reload() }
    }

    // Khung nút quét + chọn bộ lọc
    private var actionCard: some View {
        VStack(spacing: 12) {
            bigButton("Quét tài liệu", icon: "doc.viewfinder", prominent: true, tall: true) {
                if VNDocumentCameraViewController.isSupported { showScanner = true }
                else { message = "Thiết bị này không hỗ trợ quét tài liệu bằng camera." }
            }
            HStack(spacing: 12) {
                bigButton("Ảnh → PDF", icon: "photo.on.rectangle.angled", prominent: false, tall: false) {
                    showPicker = true
                }
                bigButton("Từ Tệp", icon: "folder", prominent: false, tall: false) {
                    showImporter = true
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ScanFilter.allCases) { f in
                        let on = filterRaw == f.rawValue
                        Button { filterRaw = f.rawValue } label: {
                            Label(f.title, systemImage: f.icon)
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .foregroundColor(on ? .white : .primary)
                                .background(on ? Color.accentColor : Color.gray.opacity(0.15), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 2)
            }
            Text("Khổ \((PageSize(rawValue: sizeRaw) ?? .a4).title) · \((PDFQuality(rawValue: qualityRaw) ?? .medium).title)\(ocr ? " · nhận dạng chữ" : "") — quét xong là có PDF ngay")
                .font(.caption).foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .glassBackground(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .padding(.vertical, 6)
    }

    private func bigButton(_ title: String, icon: String, prominent: Bool, tall: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if tall {
                    HStack(spacing: 10) {
                        Image(systemName: icon).font(.system(size: 28, weight: .semibold))
                        Text(title).font(.headline)
                    }
                    .padding(.vertical, 22)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                        Text(title).font(.subheadline.weight(.semibold))
                    }
                    .padding(.vertical, 14)
                }
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(prominent ? .white : .accentColor)
            .background(prominent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.accentColor.opacity(0.12)),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func row(_ doc: PDFDoc) -> some View {
        let content = HStack(spacing: 12) {
            if selecting {
                let idx = selected.firstIndex(of: doc.url)
                ZStack {
                    Circle().stroke(Color.secondary, lineWidth: 1.5).frame(width: 24, height: 24)
                        .opacity(idx == nil ? 1 : 0)
                    if let idx {
                        Circle().fill(Color.accentColor).frame(width: 24, height: 24)
                        Text("\(idx + 1)").font(.caption.bold()).foregroundColor(.white)
                    }
                }
            }
            PDFThumb(doc: doc, side: 46)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    if doc.locked { Image(systemName: "lock.fill").font(.caption).foregroundColor(.orange) }
                    Text(doc.name).font(.body.weight(.medium)).lineLimit(2)
                }
                Text("\(doc.pages) trang · \(fmtSize(doc.size)) · \(fmtDate(doc.date))")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        if selecting {
            Button {
                if let i = selected.firstIndex(of: doc.url) { selected.remove(at: i) } else { selected.append(doc.url) }
            } label: { content.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .disabled(doc.locked)
        } else {
            NavigationLink(value: doc) { content }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) { store.delete(doc.url) } label: { Label("Xoá", systemImage: "trash") }
                    Button { share = ShareItem(url: doc.url) } label: { Label("Chia sẻ", systemImage: "square.and.arrow.up") }
                        .tint(.blue)
                }
                .contextMenu {
                    Button { share = ShareItem(url: doc.url) } label: { Label("Chia sẻ", systemImage: "square.and.arrow.up") }
                    Button(role: .destructive) { store.delete(doc.url) } label: { Label("Xoá", systemImage: "trash") }
                }
        }
    }

    private var mergeBar: some View {
        Button {
            if let u = store.merge(selected), let d = store.doc(for: u) {
                selecting = false; selected = []
                path.append(d)
            } else {
                message = "Không gộp được các file đã chọn."
            }
        } label: {
            Text(selected.count < 2 ? "Chọn ít nhất 2 file theo thứ tự" : "Gộp \(selected.count) file thành 1 PDF")
                .fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 4)
        }
        .glassButton(prominent: true)
        .controlSize(.large)
        .disabled(selected.count < 2)
        .padding(.horizontal).padding(.vertical, 8)
    }

    private func open(_ url: URL) {
        if let d = store.doc(for: url) { path = [d] }
    }

    private func export(_ imgs: [UIImage]) async {
        guard !imgs.isEmpty else { return }
        if let url = await store.create(images: imgs, options: currentOptions(), autoName: autoNameEnabled()) {
            open(url)
            if autoShare { share = ShareItem(url: url) }
        } else {
            message = "Không tạo được PDF."
        }
    }

    private func importURLs(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        if let u = await store.importFiles(urls) { open(u) }
        else { message = "Không nhập được tệp đã chọn." }
    }
}

// MARK: - Xem / sửa một PDF

struct DocView: View {
    @EnvironmentObject var store: DocStore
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
    @State private var textItem: TextItem?
    @State private var showOrganizer = false
    @State private var showPassword = false
    @State private var searching = false
    @State private var query = ""
    @State private var message: String?

    init(doc: PDFDoc) { _url = State(initialValue: doc.url) }

    private var info: PDFDoc? { store.doc(for: url) }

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
                HStack(spacing: 6) {
                    if d.locked { Image(systemName: "lock.fill").foregroundColor(.orange) }
                    Text("\(d.pages) trang · \(fmtSize(d.size))")
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .glassBackground(Capsule())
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
        .confirmationDialog("Xoá tài liệu này?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Xoá", role: .destructive) { store.delete(url); dismiss() }
        }
        .confirmationDialog("PDF này chưa có chữ. Nhận dạng chữ ngay trên máy?", isPresented: $confirmOCR, titleVisibility: .visible) {
            Button("Nhận dạng chữ") { runOCR() }
        } message: {
            Text("Các trang sẽ được vẽ lại kèm lớp chữ để tìm kiếm và sao chép được.")
        }
        .sheet(item: $share) { ShareSheet(items: [$0.url]) }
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
                Button { showOrganizer = true } label: { Label("Sắp xếp / xoay / xoá trang", systemImage: "square.grid.2x2") }
                Button { rotateCurrent() } label: { Label("Xoay trang đang xem", systemImage: "rotate.right") }
                Button(role: .destructive) { deleteCurrent() } label: { Label("Xoá trang đang xem", systemImage: "minus.square") }
            }
            Section {
                Button { openText() } label: { Label("Văn bản trong PDF (OCR)", systemImage: "text.viewfinder") }
                Menu {
                    ForEach(PDFQuality.allCases) { q in
                        Button(q.title) { compress(q) }
                    }
                } label: { Label("Nén PDF", systemImage: "arrow.down.right.and.arrow.up.left") }
                Button { printDoc() } label: { Label("In", systemImage: "printer") }
            }
            Section {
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

// MARK: - Cài đặt

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("filter") private var filterRaw = ScanFilter.enhanced.rawValue
    @AppStorage("pageSize") private var sizeRaw = PageSize.a4.rawValue
    @AppStorage("quality") private var qualityRaw = PDFQuality.medium.rawValue
    @AppStorage("autoShare") private var autoShare = false
    @AppStorage("ocr") private var ocr = true
    @AppStorage("autoName") private var autoName = true
    @AppStorage("lockEnabled") private var lockEnabled = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Bộ lọc mặc định") {
                    Picker("Bộ lọc", selection: $filterRaw) {
                        ForEach(ScanFilter.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                }
                Section {
                    Picker("Khổ giấy", selection: $sizeRaw) {
                        ForEach(PageSize.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Picker("Chất lượng", selection: $qualityRaw) {
                        ForEach(PDFQuality.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                } header: { Text("PDF") } footer: {
                    Text("\"Nhẹ\" cho file nhỏ để gửi Zalo/email, \"Nét\" để in. \"Theo ảnh\" giữ nguyên tỉ lệ trang theo ảnh quét.")
                }
                Section {
                    Toggle("Nhận dạng chữ khi quét", isOn: $ocr)
                    Toggle("Tự đặt tên theo nội dung", isOn: $autoName).disabled(!ocr)
                } header: { Text("Nhận dạng chữ (OCR)") } footer: {
                    Text("PDF có lớp chữ ẩn: tìm kiếm, bôi đen, sao chép được chữ. Xử lý ngay trên máy, không cần mạng. Tên file lấy theo dòng chữ đầu tiên.")
                }
                Section {
                    Toggle("Mở chia sẻ ngay sau khi quét", isOn: $autoShare)
                } footer: {
                    Text("Bật để quét xong là hiện bảng chia sẻ/lưu PDF luôn.")
                }
                Section {
                    Toggle("Khoá app bằng Face ID", isOn: Binding(get: { lockEnabled }, set: { v in
                        Task { if await authenticate(v ? "Bật khoá Quét PDF" : "Tắt khoá Quét PDF") { lockEnabled = v } }
                    }))
                } header: { Text("Bảo mật") } footer: {
                    Text("Muốn khoá riêng từng file (kể cả khi gửi đi), mở file › ••• › Đặt mật khẩu.")
                }
                Section {
                    Label("PDF được lưu trong app Tệp › Trên iPhone › Quét PDF. Có thể mở PDF/ảnh từ app khác bằng \"Mở bằng Quét PDF\".", systemImage: "folder")
                        .font(.footnote)
                    HStack {
                        Text("Phiên bản")
                        Spacer()
                        Text("\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
