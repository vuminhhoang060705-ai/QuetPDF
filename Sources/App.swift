import SwiftUI
import PhotosUI
import PDFKit
import VisionKit

@main
struct QuetPDFApp: App {
    @StateObject private var store = DocStore()

    var body: some Scene {
        WindowGroup {
            HomeView().environmentObject(store)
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

    @State private var path: [PDFDoc] = []
    @State private var showScanner = false
    @State private var showPicker = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var share: ShareItem?
    @State private var showSettings = false
    @State private var search = ""
    @State private var message: String?
    @State private var selecting = false
    @State private var selected: [URL] = []

    private var options: PDFOptions {
        PDFOptions(filter: ScanFilter(rawValue: filterRaw) ?? .enhanced,
                   pageSize: PageSize(rawValue: sizeRaw) ?? .a4,
                   quality: PDFQuality(rawValue: qualityRaw) ?? .medium)
    }

    private var shown: [PDFDoc] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? store.docs : store.docs.filter { $0.name.localizedCaseInsensitiveContains(q) }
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
                        Text("Tài liệu (\(store.docs.count))")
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
                ToolbarItem(placement: .navigationBarTrailing) {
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
                store.busy = true
                let imgs = await loadImages(items)
                store.busy = false
                await export(imgs)
            }
        }
        .sheet(item: $share) { ShareSheet(items: [$0.url]) }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .overlay { if store.busy { BusyHUD(text: "Đang tạo PDF…") } }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .onAppear { store.reload() }
    }

    // Khung nút quét + chọn bộ lọc
    private var actionCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                bigButton("Quét tài liệu", icon: "doc.viewfinder", prominent: true) {
                    if VNDocumentCameraViewController.isSupported { showScanner = true }
                    else { message = "Thiết bị này không hỗ trợ quét tài liệu bằng camera." }
                }
                bigButton("Ảnh → PDF", icon: "photo.on.rectangle.angled", prominent: false) {
                    showPicker = true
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
            Text("Khổ \((PageSize(rawValue: sizeRaw) ?? .a4).title) · chất lượng \((PDFQuality(rawValue: qualityRaw) ?? .medium).title) — quét xong là có PDF ngay")
                .font(.caption).foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .glassBackground(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .padding(.vertical, 6)
    }

    private func bigButton(_ title: String, icon: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 30, weight: .semibold))
                Text(title).font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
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
                Text(doc.name).font(.body.weight(.medium)).lineLimit(2)
                Text("\(doc.pages) trang · \(fmtSize(doc.size)) · \(fmtDate(doc.date))")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        if selecting {
            Button {
                if let i = selected.firstIndex(of: doc.url) { selected.remove(at: i) } else { selected.append(doc.url) }
            } label: { content.contentShape(Rectangle()) }
            .buttonStyle(.plain)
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

    private func export(_ imgs: [UIImage]) async {
        guard !imgs.isEmpty else { return }
        if let url = await store.create(images: imgs, options: options) {
            if let d = store.doc(for: url) { path = [d] }
            if autoShare { share = ShareItem(url: url) }
        } else {
            message = "Không tạo được PDF."
        }
    }
}

// MARK: - Xem / sửa một PDF

struct DocView: View {
    @EnvironmentObject var store: DocStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("filter") private var filterRaw = ScanFilter.enhanced.rawValue
    @AppStorage("pageSize") private var sizeRaw = PageSize.a4.rawValue
    @AppStorage("quality") private var qualityRaw = PDFQuality.medium.rawValue

    @State private var url: URL
    @State private var token = 0
    @StateObject private var pdf = PDFController()
    @State private var showScanner = false
    @State private var showPicker = false
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var share: ShareItem?
    @State private var message: String?

    init(doc: PDFDoc) { _url = State(initialValue: doc.url) }

    private var options: PDFOptions {
        PDFOptions(filter: ScanFilter(rawValue: filterRaw) ?? .enhanced,
                   pageSize: PageSize(rawValue: sizeRaw) ?? .a4,
                   quality: PDFQuality(rawValue: qualityRaw) ?? .medium)
    }

    var body: some View {
        PDFKitView(url: url, controller: pdf)
            .id(token)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(url.deletingPathExtension().lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { share = ShareItem(url: url) } label: { Image(systemName: "square.and.arrow.up") }
                    Menu {
                        Section {
                            Button { showScanner = true } label: { Label("Quét thêm trang", systemImage: "doc.viewfinder") }
                            Button { showPicker = true } label: { Label("Thêm trang từ Ảnh", systemImage: "photo") }
                        }
                        Section {
                            Button { rotateCurrent() } label: { Label("Xoay trang đang xem", systemImage: "rotate.right") }
                            Button(role: .destructive) { deleteCurrent() } label: { Label("Xoá trang đang xem", systemImage: "minus.square") }
                        }
                        Section {
                            Button { newName = url.deletingPathExtension().lastPathComponent; renaming = true } label: {
                                Label("Đổi tên", systemImage: "pencil")
                            }
                            Button(role: .destructive) { confirmDelete = true } label: { Label("Xoá tài liệu", systemImage: "trash") }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let d = store.doc(for: url) {
                    Text("\(d.pages) trang · \(fmtSize(d.size))")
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
            .sheet(item: $share) { ShareSheet(items: [$0.url]) }
            .overlay { if store.busy { BusyHUD(text: "Đang thêm trang…") } }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            }
    }

    private func add(_ imgs: [UIImage]) async {
        guard !imgs.isEmpty else { return }
        if await store.append(images: imgs, to: url, options: options) { token += 1 }
        else { message = "Không thêm được trang." }
    }

    private func rotateCurrent() {
        guard let v = pdf.view, let doc = v.document, let page = v.currentPage else { return }
        page.rotation = (page.rotation + 90) % 360
        if PDFStore.save(doc, to: url) { store.reload(); v.layoutDocumentView() }
    }

    private func deleteCurrent() {
        guard let v = pdf.view, let doc = v.document, let i = pdf.currentIndex else { return }
        if doc.pageCount <= 1 { confirmDelete = true; return }
        doc.removePage(at: i)
        if PDFStore.save(doc, to: url) { store.reload(); token += 1 }
    }
}

// MARK: - Cài đặt

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("filter") private var filterRaw = ScanFilter.enhanced.rawValue
    @AppStorage("pageSize") private var sizeRaw = PageSize.a4.rawValue
    @AppStorage("quality") private var qualityRaw = PDFQuality.medium.rawValue
    @AppStorage("autoShare") private var autoShare = false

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
                    Toggle("Mở chia sẻ ngay sau khi quét", isOn: $autoShare)
                } footer: {
                    Text("Bật để quét xong là hiện bảng chia sẻ/lưu PDF luôn.")
                }
                Section {
                    Label("PDF được lưu trong app Tệp › Trên iPhone › Quét PDF", systemImage: "folder")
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
