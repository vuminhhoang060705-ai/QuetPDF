import SwiftUI
import PDFKit
import PencilKit

// MARK: - Tiện ích chung

struct PageInfo {
    let image: UIImage
    let size: CGSize
    let count: Int
}

func loadPage(_ url: URL, password: String?, index: Int, maxSide: CGFloat) -> PageInfo? {
    guard let d = PDFStore.open(url, password: password), d.pageCount > 0 else { return nil }
    let i = min(max(index, 0), d.pageCount - 1)
    guard let p = d.page(at: i) else { return nil }
    return PageInfo(image: PDFMaker.pageImage(p, maxSide: maxSide), size: rotatedSize(p), count: d.pageCount)
}

func fitSize(_ s: CGSize, in box: CGSize) -> CGSize {
    guard s.width > 0, s.height > 0, box.width > 0, box.height > 0 else { return .zero }
    let k = min(box.width / s.width, box.height / s.height)
    return CGSize(width: s.width * k, height: s.height * k)
}

func clamp01(_ v: CGFloat) -> CGFloat { min(1, max(0, v)) }

/// Ảnh nét vẽ PencilKit ở chế độ sáng (không bị đảo màu khi máy để giao diện tối).
func lightImage(_ d: PKDrawing, rect: CGRect, scale: CGFloat) -> UIImage {
    var img = UIImage()
    UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
        img = d.image(from: rect, scale: scale)
    }
    return img
}

/// Khung vẽ PencilKit (vẽ bằng ngón tay hoặc Apple Pencil).
struct PencilCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    var showToolPicker = false
    var ink: PKInkingTool? = nil
    var clearToken = 0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let c = PKCanvasView()
        c.drawingPolicy = .anyInput
        c.backgroundColor = .clear
        c.isOpaque = false
        c.overrideUserInterfaceStyle = .light
        c.drawing = drawing
        c.delegate = context.coordinator
        if let ink { c.tool = ink }
        context.coordinator.canvas = c
        context.coordinator.token = clearToken
        if showToolPicker {
            let p = PKToolPicker()
            p.colorUserInterfaceStyle = .light
            p.addObserver(c)
            p.setVisible(true, forFirstResponder: c)
            context.coordinator.picker = p
            DispatchQueue.main.async { c.becomeFirstResponder() }
        }
        return c
    }

    func updateUIView(_ c: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        if let ink { c.tool = ink }
        if context.coordinator.token != clearToken {
            context.coordinator.token = clearToken
            c.drawing = PKDrawing()
        }
    }

    static func dismantleUIView(_ c: PKCanvasView, coordinator: Coordinator) {
        coordinator.picker?.setVisible(false, forFirstResponder: c)
        c.resignFirstResponder()
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: PencilCanvas
        var picker: PKToolPicker?
        weak var canvas: PKCanvasView?
        var token = 0
        init(_ p: PencilCanvas) { parent = p }
        func canvasViewDrawingDidChange(_ c: PKCanvasView) {
            parent.drawing = c.drawing
        }
    }
}

// MARK: - Vẽ chữ ký

struct SignatureDrawSheet: View {
    var onSaved: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var drawing = PKDrawing()
    @State private var blue = true
    @State private var clear = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Ký vào khung bên dưới bằng ngón tay hoặc Apple Pencil")
                    .font(.footnote).foregroundColor(.secondary)
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white)
                    Rectangle().fill(Color.gray.opacity(0.35)).frame(height: 1)
                        .padding(.horizontal, 24).padding(.bottom, 50)
                    PencilCanvas(drawing: $drawing,
                                 ink: PKInkingTool(.pen, color: blue ? UIColor(red: 0.05, green: 0.2, blue: 0.75, alpha: 1) : .black, width: 6),
                                 clearToken: clear)
                }
                .frame(height: 240)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.gray.opacity(0.3)))
                Picker("Màu mực", selection: $blue) {
                    Text("Mực xanh").tag(true)
                    Text("Mực đen").tag(false)
                }
                .pickerStyle(.segmented)
                Spacer()
            }
            .padding()
            .navigationTitle("Chữ ký của bạn")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Xoá nét") { clear += 1; drawing = PKDrawing() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        let r = drawing.bounds.insetBy(dx: -8, dy: -8)
                        let img = lightImage(drawing, rect: r, scale: 3)
                        SignatureStore.save(img)
                        onSaved(img)
                        dismiss()
                    }
                    .disabled(drawing.strokes.isEmpty)
                }
            }
        }
    }
}

// MARK: - Đặt chữ ký lên trang

struct SignPlaceSheet: View {
    let url: URL
    let password: String?
    let startPage: Int
    var onDone: (URL) -> Void

    @EnvironmentObject var store: DocStore
    @Environment(\.dismiss) private var dismiss
    @State private var signature: UIImage? = SignatureStore.load()
    @State private var drawNew = false
    @State private var page = 0
    @State private var info: PageInfo?
    @State private var center = CGPoint(x: 0.7, y: 0.82)
    @State private var width: CGFloat = 0.3
    @State private var asCopy = false
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let sig = signature, let info {
                    GeometryReader { geo in
                        let fit = fitSize(info.size, in: geo.size)
                        let w = width * fit.width
                        let h = w * sig.size.height / max(sig.size.width, 1)
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: info.image).resizable().frame(width: fit.width, height: fit.height)
                            Image(uiImage: sig).resizable()
                                .frame(width: w, height: h)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [4])))
                                .position(x: center.x * fit.width + drag.width, y: center.y * fit.height + drag.height)
                                .gesture(DragGesture()
                                    .updating($drag) { v, s, _ in s = v.translation }
                                    .onEnded { v in
                                        center = CGPoint(x: clamp01(center.x + v.translation.width / fit.width),
                                                         y: clamp01(center.y + v.translation.height / fit.height))
                                    })
                        }
                        .frame(width: fit.width, height: fit.height)
                        .shadow(color: .black.opacity(0.15), radius: 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    VStack(spacing: 10) {
                        Text("Kéo chữ ký tới chỗ cần ký").font(.footnote).foregroundColor(.secondary)
                        HStack {
                            Image(systemName: "textformat.size.smaller")
                            Slider(value: $width, in: 0.1...0.7)
                            Image(systemName: "textformat.size.larger")
                        }
                        if info.count > 1 {
                            Stepper("Trang \(page + 1)/\(info.count)", value: $page, in: 0...(info.count - 1))
                        }
                        Toggle("Lưu thành bản sao (giữ bản gốc)", isOn: $asCopy)
                        Button { drawNew = true } label: { Label("Vẽ chữ ký mới", systemImage: "signature") }
                    }
                    .padding(.horizontal)
                } else if signature == nil {
                    Spacer()
                    Image(systemName: "signature").font(.system(size: 50)).foregroundStyle(.tint)
                    Text("Bạn chưa có chữ ký").font(.headline)
                    Button("Vẽ chữ ký") { drawNew = true }.glassButton(prominent: true).controlSize(.large)
                    Spacer()
                } else {
                    ProgressView().frame(maxHeight: .infinity)
                }
            }
            .padding(.vertical)
            .navigationTitle("Ký tên")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ký") { apply() }.disabled(signature == nil || info == nil)
                }
            }
            .sheet(isPresented: $drawNew) { SignatureDrawSheet { signature = $0 } }
            .task(id: page) { info = loadPage(url, password: password, index: page, maxSide: 1400) }
            .onAppear { page = startPage }
        }
    }

    private func apply() {
        guard let sig = signature, info != nil else { return }
        let target = page
        let c = center
        let wN = width
        let aspect = sig.size.height / max(sig.size.width, 1)
        Task {
            let u = await store.stamp(url, password: password, copySuffix: asCopy ? "đã ký" : nil, status: "Đang ký…") { i, _, size in
                guard i == target else { return }
                let w = wN * size.width
                let h = w * aspect
                sig.draw(in: CGRect(x: c.x * size.width - w / 2, y: c.y * size.height - h / 2, width: w, height: h))
            }
            if let u { onDone(u); dismiss() }
        }
    }
}

// MARK: - Chữ mờ

struct WatermarkSheet: View {
    let url: URL
    let password: String?
    var onDone: (URL) -> Void

    @EnvironmentObject var store: DocStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = "Chỉ dùng để nộp hồ sơ - " + fmtDay(Date())
    @State private var tiled = false
    @State private var colorIdx = 0
    @State private var opacity: CGFloat = 0.3
    @State private var scale: CGFloat = 0.08
    @State private var asCopy = true
    @State private var info: PageInfo?
    @State private var preview: UIImage?

    private let colors: [(String, UIColor)] = [("Xám", .gray), ("Đỏ", .systemRed), ("Xanh", .systemBlue)]

    private var spec: WatermarkSpec {
        WatermarkSpec(text: text, color: colors[colorIdx].1, opacity: opacity, scale: scale, tiled: tiled)
    }
    private var key: String { "\(text)|\(tiled)|\(colorIdx)|\(opacity)|\(scale)" }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        if let preview {
                            Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 260)
                                .shadow(color: .black.opacity(0.15), radius: 4)
                        } else {
                            ProgressView().frame(height: 200)
                        }
                        Spacer()
                    }
                }
                Section("Nội dung") {
                    TextField("Chữ đóng dấu", text: $text, axis: .vertical)
                }
                Section("Kiểu") {
                    Picker("Cách đặt", selection: $tiled) {
                        Text("Một dòng giữa trang").tag(false)
                        Text("Phủ kín trang").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Picker("Màu", selection: $colorIdx) {
                        ForEach(0..<colors.count, id: \.self) { Text(colors[$0].0).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    HStack { Text("Độ đậm"); Slider(value: $opacity, in: 0.1...0.7) }
                    HStack { Text("Cỡ chữ"); Slider(value: $scale, in: 0.03...0.14) }
                }
                Section {
                    Toggle("Lưu thành bản sao (giữ bản gốc)", isOn: $asCopy)
                } footer: {
                    Text("Chữ mờ được in lên mọi trang, giúp tránh bị dùng bản sao giấy tờ vào việc khác.")
                }
            }
            .navigationTitle("Đóng dấu chữ mờ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Áp dụng") { apply() }.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .task { info = loadPage(url, password: password, index: 0, maxSide: 900); render() }
            .onChange(of: key) { _ in render() }
        }
    }

    private func render() {
        guard let info else { return }
        let s = spec
        let f = UIGraphicsImageRendererFormat()
        f.scale = 900 / max(info.size.width, info.size.height)
        preview = UIGraphicsImageRenderer(size: info.size, format: f).image { ctx in
            info.image.draw(in: CGRect(origin: .zero, size: info.size))
            s.draw(in: ctx.cgContext, size: info.size)
        }
    }

    private func apply() {
        let s = spec
        Task {
            let u = await store.stamp(url, password: password, copySuffix: asCopy ? "đóng dấu" : nil, status: "Đang đóng dấu…") { _, cg, size in
                s.draw(in: cg, size: size)
            }
            if let u { onDone(u); dismiss() }
        }
    }
}

func fmtDay(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "dd/MM/yyyy"
    return f.string(from: d)
}

// MARK: - Ghi chú / vẽ lên trang

struct TextMark: Identifiable {
    let id = UUID()
    var text: String
    var pos: CGPoint      // tâm, chuẩn hoá 0…1
    var size: CGFloat     // cỡ chữ / chiều rộng trang
    var colorIdx: Int
}

let markColors: [UIColor] = [.black, .systemRed, .systemBlue]

struct AnnotateSheet: View {
    let url: URL
    let password: String?
    let startPage: Int
    var onDone: (URL) -> Void

    @EnvironmentObject var store: DocStore
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var info: PageInfo?
    @State private var drawing = PKDrawing()
    @State private var texts: [TextMark] = []
    @State private var selected: UUID?
    @State private var asking = false
    @State private var newText = ""
    @State private var asCopy = false
    @State private var fit: CGSize = .zero
    @State private var dragStart: CGPoint?

    private var dirty: Bool { !drawing.strokes.isEmpty || !texts.isEmpty }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                topBar
                if let info {
                    GeometryReader { geo in
                        let f = fitSize(info.size, in: geo.size)
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: info.image).resizable().frame(width: f.width, height: f.height)
                            PencilCanvas(drawing: $drawing, showToolPicker: true)
                                .frame(width: f.width, height: f.height)
                            ForEach($texts) { $t in
                                Text(t.text)
                                    .font(.system(size: max(6, t.size * f.width), weight: .semibold))
                                    .foregroundColor(Color(markColors[t.colorIdx]))
                                    .padding(2)
                                    .overlay(RoundedRectangle(cornerRadius: 3)
                                        .stroke(selected == t.id ? Color.accentColor : .clear, style: StrokeStyle(lineWidth: 1, dash: [3])))
                                    .position(x: t.pos.x * f.width, y: t.pos.y * f.height)
                                    .onTapGesture { selected = t.id }
                                    .gesture(DragGesture()
                                        .onChanged { v in
                                            if dragStart == nil { dragStart = t.pos; selected = t.id }
                                            if let s = dragStart {
                                                t.pos = CGPoint(x: clamp01(s.x + v.translation.width / f.width),
                                                                y: clamp01(s.y + v.translation.height / f.height))
                                            }
                                        }
                                        .onEnded { _ in dragStart = nil })
                            }
                        }
                        .frame(width: f.width, height: f.height)
                        .clipped()
                        .shadow(color: .black.opacity(0.15), radius: 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onAppear { fit = f }
                        .onChange(of: geo.size) { _ in fit = fitSize(info.size, in: geo.size) }
                    }
                    .padding(.bottom, 90)
                } else {
                    ProgressView().frame(maxHeight: .infinity)
                }
            }
            .navigationTitle("Ghi chú")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Lưu") { apply() }.disabled(!dirty) }
            }
            .alert("Thêm chữ", isPresented: $asking) {
                TextField("Nội dung", text: $newText)
                Button("Thêm") {
                    let t = newText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty {
                        let m = TextMark(text: t, pos: CGPoint(x: 0.5, y: 0.4), size: 0.035, colorIdx: 1)
                        texts.append(m)
                        selected = m.id
                    }
                    newText = ""
                }
                Button("Huỷ", role: .cancel) { newText = "" }
            }
            .task(id: page) { info = loadPage(url, password: password, index: page, maxSide: 1600) }
            .onAppear { page = startPage }
        }
    }

    private var topBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button { asking = true } label: { Label("Thêm chữ", systemImage: "textformat") }
                    .glassButton()
                if let info, info.count > 1 {
                    Stepper("Trang \(page + 1)/\(info.count)", value: $page, in: 0...(info.count - 1))
                        .disabled(dirty)
                }
            }
            if let i = texts.firstIndex(where: { $0.id == selected }) {
                HStack(spacing: 10) {
                    Picker("Màu", selection: $texts[i].colorIdx) {
                        Text("Đen").tag(0); Text("Đỏ").tag(1); Text("Xanh").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                    Slider(value: $texts[i].size, in: 0.015...0.09)
                    Button(role: .destructive) { texts.remove(at: i); selected = nil } label: { Image(systemName: "trash") }
                }
            }
            Toggle("Lưu thành bản sao (giữ bản gốc)", isOn: $asCopy).font(.footnote)
        }
        .padding(.horizontal)
    }

    private func apply() {
        guard let info, fit.width > 0 else { return }
        let target = page
        let overlay: UIImage? = drawing.strokes.isEmpty ? nil
            : lightImage(drawing, rect: CGRect(origin: .zero, size: fit), scale: max(2, info.size.width / fit.width * 2))
        let marks = texts
        Task {
            let u = await store.stamp(url, password: password, copySuffix: asCopy ? "ghi chú" : nil, status: "Đang lưu ghi chú…") { i, _, size in
                guard i == target else { return }
                overlay?.draw(in: CGRect(origin: .zero, size: size))
                for m in marks {
                    let s = NSAttributedString(string: m.text, attributes: [
                        .font: UIFont.systemFont(ofSize: max(4, m.size * size.width), weight: .semibold),
                        .foregroundColor: markColors[m.colorIdx]
                    ])
                    let w = s.size()
                    s.draw(at: CGPoint(x: m.pos.x * size.width - w.width / 2, y: m.pos.y * size.height - w.height / 2))
                }
            }
            if let u { onDone(u); dismiss() }
        }
    }
}

// MARK: - Xem lại trước khi lưu

struct ReviewPage: Identifiable {
    let id = UUID()
    let original: UIImage
    var turns = 0
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    var filter: ScanFilter
    var thumb: UIImage?
}

struct ReviewBatch: Identifiable {
    let id = UUID()
    let images: [UIImage]
}

struct ReviewSheet: View {
    let images: [UIImage]
    var onDone: ([UIImage], [ScanFilter]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pages: [ReviewPage] = []
    @State private var cropping: UUID?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($pages) { $p in
                        let i = pages.firstIndex(where: { $0.id == p.id }) ?? 0
                        HStack(spacing: 12) {
                            Group {
                                if let t = p.thumb { Image(uiImage: t).resizable().scaledToFit() }
                                else { Color.gray.opacity(0.15) }
                            }
                            .frame(width: 64, height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Trang \(i + 1)").font(.subheadline.weight(.semibold))
                                Menu {
                                    Picker("Bộ lọc", selection: $p.filter) {
                                        ForEach(ScanFilter.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                                    }
                                } label: {
                                    Label(p.filter.title, systemImage: p.filter.icon).font(.footnote)
                                }
                                .onChange(of: p.filter) { _ in refresh(p.id) }
                            }
                            Spacer()
                            Button { cropping = p.id } label: { Image(systemName: "crop").font(.title3) }
                                .buttonStyle(.borderless)
                            Button {
                                p.turns += 1
                                p.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
                                refresh(p.id)
                            } label: { Image(systemName: "rotate.right").font(.title3) }
                                .buttonStyle(.borderless)
                        }
                    }
                    .onMove { pages.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { pages.remove(atOffsets: $0) }
                } footer: {
                    Text("Đổi bộ lọc, cắt, xoay từng trang. Kéo ≡ để đổi thứ tự, ⊖ để bỏ trang.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Xem lại \(pages.count) trang")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu PDF") { save() }.disabled(pages.isEmpty || saving)
                }
            }
            .overlay { if saving { BusyHUD(text: "Đang chuẩn bị…") } }
            .sheet(item: Binding(get: { cropping.flatMap { id in pages.first { $0.id == id } } },
                                 set: { if $0 == nil { cropping = nil } })) { p in
                CropSheet(image: PDFMaker.prepare(p.original, turns: p.turns, crop: CGRect(x: 0, y: 0, width: 1, height: 1), maxSide: 1400),
                          crop: p.crop) { r in
                    if let i = pages.firstIndex(where: { $0.id == p.id }) {
                        pages[i].crop = r
                        refresh(p.id)
                    }
                }
            }
            .onAppear {
                if pages.isEmpty {
                    let f = currentOptions().filter
                    pages = images.map { ReviewPage(original: $0, filter: f) }
                    for p in pages { refresh(p.id) }
                }
            }
        }
    }

    private func refresh(_ id: UUID) {
        guard let i = pages.firstIndex(where: { $0.id == id }) else { return }
        let p = pages[i]
        let small = PDFMaker.prepare(p.original, turns: p.turns, crop: p.crop, maxSide: 360)
        pages[i].thumb = PDFMaker.filtered(small, p.filter)
    }

    private func save() {
        saving = true
        let list = pages
        let side = currentOptions().side
        Task {
            let imgs = await Task.detached(priority: .userInitiated) {
                list.map { PDFMaker.prepare($0.original, turns: $0.turns, crop: $0.crop, maxSide: side) }
            }.value
            saving = false
            onDone(imgs, list.map { $0.filter })
            dismiss()
        }
    }
}

struct CropSheet: View {
    let image: UIImage
    @State var crop: CGRect
    var onDone: (CGRect) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var start: CGRect?

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let f = fitSize(image.size, in: CGSize(width: geo.size.width - 40, height: geo.size.height - 40))
                let r = CGRect(x: crop.minX * f.width, y: crop.minY * f.height, width: crop.width * f.width, height: crop.height * f.height)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image).resizable().frame(width: f.width, height: f.height)
                    Path { p in
                        p.addRect(CGRect(origin: .zero, size: f))
                        p.addRect(r)
                    }
                    .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                    Rectangle().stroke(Color.white, lineWidth: 2)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                    ForEach(0..<4, id: \.self) { c in
                        let pt = CGPoint(x: c % 2 == 0 ? r.minX : r.maxX, y: c < 2 ? r.minY : r.maxY)
                        Circle().fill(Color.white).frame(width: 26, height: 26)
                            .shadow(radius: 2)
                            .position(pt)
                            .gesture(DragGesture()
                                .onChanged { v in drag(corner: c, by: v.translation, fit: f) }
                                .onEnded { _ in start = nil })
                    }
                }
                .frame(width: f.width, height: f.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color.black.opacity(0.9).ignoresSafeArea())
            .navigationTitle("Cắt trang")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Đặt lại") { crop = CGRect(x: 0, y: 0, width: 1, height: 1) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { onDone(crop); dismiss() }
                }
            }
        }
    }

    private func drag(corner c: Int, by t: CGSize, fit f: CGSize) {
        if start == nil { start = crop }
        guard let s = start, f.width > 0, f.height > 0 else { return }
        let dx = t.width / f.width, dy = t.height / f.height
        let minSize: CGFloat = 0.1
        var x0 = s.minX, y0 = s.minY, x1 = s.maxX, y1 = s.maxY
        if c % 2 == 0 { x0 = min(max(0, s.minX + dx), x1 - minSize) } else { x1 = max(min(1, s.maxX + dx), x0 + minSize) }
        if c < 2 { y0 = min(max(0, s.minY + dy), y1 - minSize) } else { y1 = max(min(1, s.maxY + dy), y0 + minSize) }
        crop = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

// MARK: - Chọn trang (tách PDF / xuất ảnh)

enum PickMode: Identifiable {
    case split, images
    var id: Int { self == .split ? 0 : 1 }
}

struct PagePicker: View {
    let url: URL
    let password: String?
    let mode: PickMode
    var onDone: ([Int]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var thumbs: [UIImage] = []
    @State private var picked: Set<Int> = []

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 14) {
                    ForEach(thumbs.indices, id: \.self) { i in
                        Button {
                            if picked.contains(i) { picked.remove(i) } else { picked.insert(i) }
                        } label: {
                            VStack(spacing: 4) {
                                Image(uiImage: thumbs[i]).resizable().scaledToFit()
                                    .frame(height: 130)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(picked.contains(i) ? Color.accentColor : Color.gray.opacity(0.3),
                                                lineWidth: picked.contains(i) ? 3 : 0.5))
                                    .overlay(alignment: .topTrailing) {
                                        Image(systemName: picked.contains(i) ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(picked.contains(i) ? Color.accentColor : Color.gray)
                                            .background(Circle().fill(Color.white))
                                            .padding(5)
                                    }
                                Text("Trang \(i + 1)").font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .overlay { if thumbs.isEmpty { ProgressView() } }
            .safeAreaInset(edge: .bottom) {
                Button {
                    onDone(picked.sorted())
                    dismiss()
                } label: {
                    Text(picked.isEmpty ? "Chọn trang" :
                         (mode == .split ? "Tách \(picked.count) trang thành PDF mới" : "Xuất \(picked.count) trang ra ảnh JPG"))
                        .fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .glassButton(prominent: true)
                .controlSize(.large)
                .disabled(picked.isEmpty)
                .padding()
            }
            .navigationTitle(mode == .split ? "Tách trang" : "Xuất ảnh JPG")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(picked.count == thumbs.count && !thumbs.isEmpty ? "Bỏ chọn" : "Chọn hết") {
                        picked = picked.count == thumbs.count ? [] : Set(thumbs.indices)
                    }
                }
            }
            .task {
                guard thumbs.isEmpty, let d = PDFStore.open(url, password: password) else { return }
                var out: [UIImage] = []
                for i in 0..<d.pageCount {
                    if let p = d.page(at: i) { out.append(PDFMaker.pageImage(p, maxSide: 260)) }
                }
                thumbs = out
                if mode == .images { picked = Set(out.indices) }
            }
        }
    }
}
