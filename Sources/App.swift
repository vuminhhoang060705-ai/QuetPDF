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

final class Nav: ObservableObject {
    @Published var path = NavigationPath()
}

struct RootView: View {
    @EnvironmentObject var store: DocStore
    @StateObject private var nav = Nav()
    @Environment(\.scenePhase) private var phase
    @AppStorage("lockEnabled") private var lockEnabled = false
    @State private var unlocked = false

    var body: some View {
        ZStack {
            NavigationStack(path: $nav.path) {
                LibraryView(folder: nil)
                    .navigationDestination(for: PDFDoc.self) { DocView(doc: $0) }
                    .navigationDestination(for: FolderRef.self) { LibraryView(folder: $0.url) }
            }
            .environmentObject(nav)
            .overlay { if store.busy { BusyHUD(text: store.status) } }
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

enum ScanKind: Int, Identifiable {
    case doc, card
    var id: Int { rawValue }
}

/// Menu "Chuyển vào thư mục".
struct MoveMenu: View {
    let url: URL
    var onMoved: (URL) -> Void
    var onNewFolder: () -> Void
    @EnvironmentObject var store: DocStore

    var body: some View {
        Menu {
            if !sameFile(url.deletingLastPathComponent(), store.root) {
                Button { if let u = store.move(url, to: store.root) { onMoved(u) } } label: {
                    Label("Ra ngoài cùng", systemImage: "arrow.up.doc")
                }
            }
            ForEach(store.folders.filter { !sameFile($0.url, url.deletingLastPathComponent()) }) { f in
                Button { if let u = store.move(url, to: f.url) { onMoved(u) } } label: {
                    Label(f.name, systemImage: "folder")
                }
            }
            Button { onNewFolder() } label: { Label("Thư mục mới…", systemImage: "folder.badge.plus") }
        } label: { Label("Chuyển vào thư mục", systemImage: "folder") }
    }
}

// MARK: - Danh sách tài liệu (màn hình chính và từng thư mục)

struct LibraryView: View {
    let folder: URL?

    @EnvironmentObject var store: DocStore
    @EnvironmentObject var nav: Nav
    @AppStorage("filter") private var filterRaw = ScanFilter.enhanced.rawValue
    @AppStorage("pageSize") private var sizeRaw = PageSize.a4.rawValue
    @AppStorage("quality") private var qualityRaw = PDFQuality.medium.rawValue
    @AppStorage("autoShare") private var autoShare = false
    @AppStorage("ocr") private var ocr = true
    @AppStorage("review") private var review = false
    @AppStorage("sort") private var sortRaw = DocSort.date.rawValue

    @State private var scan: ScanKind?
    @State private var pending: [UIImage] = []
    @State private var pendingKind: ScanKind = .doc
    @State private var cardIntro = false
    @State private var showPicker = false
    @State private var showImporter = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var reviewBatch: ReviewBatch?
    @State private var share: ShareItem?
    @State private var showSettings = false
    @State private var search = ""
    @State private var message: String?
    @State private var selecting = false
    @State private var selected: [URL] = []
    @State private var askFolder = false
    @State private var folderName = ""
    @State private var moveAfterCreate: URL?
    @State private var renaming: FolderRef?
    @State private var deleting: FolderRef?

    private var isRoot: Bool { folder == nil }
    private var dir: URL { folder ?? store.root }

    private var shown: [PDFDoc] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let base = (isRoot && !q.isEmpty) ? store.docs : store.docs(in: dir)
        let list = q.isEmpty ? base : base.filter { $0.name.localizedCaseInsensitiveContains(q) }
        switch DocSort(rawValue: sortRaw) ?? .date {
        case .date: return list
        case .name: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size: return list.sorted { $0.size > $1.size }
        }
    }

    var body: some View {
        List {
            Section { actionCard }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

            if isRoot && search.isEmpty {
                Section {
                    ForEach(store.folders) { f in folderRow(f) }
                    if store.folders.isEmpty {
                        Text("Tạo thư mục để chia tài liệu: Học tập, Giấy tờ, Hoá đơn…")
                            .font(.footnote).foregroundColor(.secondary)
                    }
                } header: {
                    HStack {
                        Text("Thư mục")
                        Spacer()
                        Button { askFolder = true } label: { Label("Mới", systemImage: "folder.badge.plus") }
                            .font(.footnote.weight(.semibold))
                            .textCase(nil)
                    }
                }
            }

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
                    let ds = store.docs(in: dir)
                    Text("Tài liệu (\(ds.count)) · \(fmtSize(isRoot ? store.totalSize : ds.reduce(0) { $0 + $1.size }))")
                    Spacer()
                    if ds.count > 1 {
                        Button(selecting ? "Xong" : "Gộp PDF") {
                            selecting.toggle(); selected = []
                        }
                        .font(.footnote.weight(.semibold))
                        .textCase(nil)
                    }
                }
            }
        }
        .navigationTitle(folder?.lastPathComponent ?? "Quét PDF")
        .searchable(text: $search, prompt: isRoot ? "Tìm trong tất cả tài liệu" : "Tìm trong thư mục")
        .refreshable { store.reload() }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Sắp xếp", selection: $sortRaw) {
                        ForEach(DocSort.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                } label: { Image(systemName: "arrow.up.arrow.down") }
                if isRoot {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting { mergeBar }
        }
        .fullScreenCover(item: $scan, onDismiss: handleScanned) { kind in
            DocumentScanner(onFinish: { imgs in
                pending = imgs
                pendingKind = kind
                scan = nil
            }, onCancel: { scan = nil })
            .ignoresSafeArea()
        }
        .confirmationDialog("Quét CCCD / thẻ", isPresented: $cardIntro, titleVisibility: .visible) {
            Button("Bắt đầu quét") { scan = .card }
        } message: {
            Text("Chụp mặt trước, rồi mặt sau, rồi bấm Lưu. Hai mặt được ghép lên 1 trang A4 đúng kích thước thật để in hoặc nộp hồ sơ.")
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
                handleImages(imgs)
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await importURLs(urls) } }
        }
        .onOpenURL { u in
            guard isRoot else { return }
            Task { await importURLs([u]) }
        }
        .sheet(item: $reviewBatch) { b in
            ReviewSheet(images: b.images) { imgs, filters in
                Task { await export(imgs, filters: filters) }
            }
        }
        .sheet(item: $share) { ShareSheet(items: [$0.url]) }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .alert("Thư mục mới", isPresented: $askFolder) {
            TextField("Tên thư mục", text: $folderName)
            Button("Tạo") {
                if let f = store.createFolder(folderName), let m = moveAfterCreate { _ = store.move(m, to: f) }
                moveAfterCreate = nil
                folderName = ""
            }
            Button("Huỷ", role: .cancel) { moveAfterCreate = nil; folderName = "" }
        }
        .alert("Đổi tên thư mục", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Tên thư mục", text: $folderName)
            Button("Lưu") {
                if let f = renaming, !store.renameFolder(f, to: folderName) { message = "Không đổi tên được (trùng tên?)." }
                folderName = ""
            }
            Button("Huỷ", role: .cancel) { folderName = "" }
        }
        .confirmationDialog("Xoá thư mục \"\(deleting?.name ?? "")\"?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Xoá thư mục và \(deleting.map { store.docs(in: $0.url).count } ?? 0) tài liệu bên trong", role: .destructive) {
                if let f = deleting { store.deleteFolder(f) }
            }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .onAppear { store.reload() }
    }

    // Khung nút quét + chọn bộ lọc
    private var actionCard: some View {
        VStack(spacing: 12) {
            bigButton("Quét tài liệu", icon: "doc.viewfinder", prominent: true, tall: true) {
                if VNDocumentCameraViewController.isSupported { scan = .doc }
                else { message = "Thiết bị này không hỗ trợ quét tài liệu bằng camera." }
            }
            HStack(spacing: 10) {
                bigButton("Ảnh", icon: "photo.on.rectangle.angled", prominent: false, tall: false) { showPicker = true }
                bigButton("Tệp", icon: "folder", prominent: false, tall: false) { showImporter = true }
                bigButton("CCCD", icon: "person.text.rectangle", prominent: false, tall: false) {
                    if VNDocumentCameraViewController.isSupported { cardIntro = true }
                    else { message = "Thiết bị này không hỗ trợ quét tài liệu bằng camera." }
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
            Text(caption)
                .font(.caption).foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .glassBackground(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .padding(.vertical, 6)
    }

    private var caption: String {
        var s = "Khổ \((PageSize(rawValue: sizeRaw) ?? .a4).title) · \((PDFQuality(rawValue: qualityRaw) ?? .medium).title)"
        if ocr { s += " · nhận dạng chữ" }
        if review { s += " · xem lại trước khi lưu" }
        if let folder { s += " — lưu vào \"\(folder.lastPathComponent)\"" }
        return s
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
                    VStack(spacing: 5) {
                        Image(systemName: icon).font(.system(size: 20, weight: .semibold))
                        Text(title).font(.footnote.weight(.semibold))
                    }
                    .padding(.vertical, 12)
                }
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(prominent ? .white : .accentColor)
            .background(prominent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.accentColor.opacity(0.12)),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func folderRow(_ f: FolderRef) -> some View {
        let ds = store.docs(in: f.url)
        return NavigationLink(value: f) {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill").font(.title2).foregroundStyle(.tint)
                    .frame(width: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(f.name).font(.body.weight(.medium))
                    Text("\(ds.count) tài liệu · \(fmtSize(ds.reduce(0) { $0 + $1.size }))")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { deleting = f } label: { Label("Xoá", systemImage: "trash") }
            Button { folderName = f.name; renaming = f } label: { Label("Đổi tên", systemImage: "pencil") }
                .tint(.orange)
        }
        .contextMenu {
            Button { folderName = f.name; renaming = f } label: { Label("Đổi tên", systemImage: "pencil") }
            Button(role: .destructive) { deleting = f } label: { Label("Xoá", systemImage: "trash") }
        }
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
                if isRoot && !search.isEmpty && !sameFile(doc.folder, store.root) {
                    Label(doc.folder.lastPathComponent, systemImage: "folder").font(.caption2).foregroundColor(.secondary)
                }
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
                    MoveMenu(url: doc.url, onMoved: { _ in }, onNewFolder: { moveAfterCreate = doc.url; askFolder = true })
                    Button(role: .destructive) { store.delete(doc.url) } label: { Label("Xoá", systemImage: "trash") }
                }
        }
    }

    private var mergeBar: some View {
        Button {
            if let u = store.merge(selected, into: folder), let d = store.doc(for: u) {
                selecting = false; selected = []
                nav.path.append(d)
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
        if let d = store.doc(for: url) { nav.path.append(d) }
    }

    private func handleScanned() {
        let imgs = pending
        pending = []
        guard !imgs.isEmpty else { return }
        if pendingKind == .card {
            Task {
                if let u = await store.createIDCard(images: imgs, folder: folder) { open(u) }
                else { message = "Không tạo được PDF." }
            }
        } else {
            handleImages(imgs)
        }
    }

    private func handleImages(_ imgs: [UIImage]) {
        guard !imgs.isEmpty else { return }
        if review { reviewBatch = ReviewBatch(images: imgs) }
        else { Task { await export(imgs, filters: nil) } }
    }

    private func export(_ imgs: [UIImage], filters: [ScanFilter]?) async {
        guard !imgs.isEmpty else { return }
        if let url = await store.create(images: imgs, options: currentOptions(), autoName: autoNameEnabled(),
                                        folder: folder, filters: filters) {
            open(url)
            if autoShare { share = ShareItem(url: url) }
        } else {
            message = "Không tạo được PDF."
        }
    }

    private func importURLs(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        if let u = await store.importFiles(urls, folder: folder) { open(u) }
        else { message = "Không nhập được tệp đã chọn." }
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
    @AppStorage("review") private var review = false
    @AppStorage("lockEnabled") private var lockEnabled = false
    @State private var drawSignature = false
    @State private var hasSignature = SignatureStore.load() != nil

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
                    Toggle("Xem lại & chỉnh trước khi lưu", isOn: $review)
                    Toggle("Mở chia sẻ ngay sau khi quét", isOn: $autoShare)
                } header: { Text("Sau khi quét") } footer: {
                    Text("Xem lại: cắt khung, xoay, đổi bộ lọc từng trang, sắp xếp hoặc bỏ trang trước khi tạo PDF. Tắt để quét xong là có PDF ngay.")
                }
                Section {
                    Toggle("Nhận dạng chữ khi quét", isOn: $ocr)
                    Toggle("Tự đặt tên theo nội dung", isOn: $autoName).disabled(!ocr)
                } header: { Text("Nhận dạng chữ (OCR)") } footer: {
                    Text("PDF có lớp chữ ẩn: tìm kiếm, bôi đen, sao chép được chữ. Xử lý ngay trên máy, không cần mạng.")
                }
                Section("Chữ ký") {
                    Button { drawSignature = true } label: {
                        Label(hasSignature ? "Vẽ lại chữ ký" : "Tạo chữ ký", systemImage: "signature")
                    }
                    if hasSignature {
                        Button(role: .destructive) {
                            try? FileManager.default.removeItem(at: SignatureStore.url)
                            hasSignature = false
                        } label: { Label("Xoá chữ ký đã lưu", systemImage: "trash") }
                    }
                }
                Section {
                    Toggle("Khoá app bằng Face ID", isOn: Binding(get: { lockEnabled }, set: { v in
                        Task { if await authenticate(v ? "Bật khoá Quét PDF" : "Tắt khoá Quét PDF") { lockEnabled = v } }
                    }))
                } header: { Text("Bảo mật") } footer: {
                    Text("Muốn khoá riêng từng file (kể cả khi gửi đi), mở file › ••• › Đặt mật khẩu.")
                }
                Section {
                    Label("PDF được lưu trong app Tệp › Trên iPhone › Quét PDF (kể cả thư mục). Có thể mở PDF/ảnh từ app khác bằng \"Mở bằng Quét PDF\".", systemImage: "folder")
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
            .sheet(isPresented: $drawSignature) {
                SignatureDrawSheet { _ in hasSignature = true }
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
