import SwiftUI
import PDFKit

// MARK: - Sắp xếp, xoay, xoá trang

struct PageOrganizer: View {
    let url: URL
    let password: String?
    var onSaved: () -> Void

    @EnvironmentObject var store: DocStore
    @Environment(\.dismiss) private var dismiss

    struct PageItem: Identifiable {
        let id = UUID()
        let page: PDFPage
        var thumb: UIImage
    }

    @State private var items: [PageItem] = []
    @State private var loaded = false
    @State private var changed = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                        HStack(spacing: 12) {
                            Image(uiImage: it.thumb)
                                .resizable().scaledToFit()
                                .frame(width: 46, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.gray.opacity(0.3), lineWidth: 0.5))
                            Text("Trang \(i + 1)").font(.body.weight(.medium))
                            Spacer()
                            Button { rotate(i) } label: {
                                Image(systemName: "rotate.right").font(.title3)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .onMove { from, to in items.move(fromOffsets: from, toOffset: to); changed = true }
                    .onDelete { idx in items.remove(atOffsets: idx); changed = true }
                } footer: {
                    Text("Kéo ≡ để đổi thứ tự, bấm ⊖ để xoá, bấm nút xoay để xoay trang 90°.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .overlay { if !loaded { ProgressView() } }
            .navigationTitle("Sắp xếp trang")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { save() }.disabled(!changed || items.isEmpty)
                }
            }
            .alert("Không lưu được", isPresented: $failed) { Button("OK", role: .cancel) {} }
        }
        .task { load() }
    }

    private func load() {
        guard !loaded, let d = PDFStore.open(url, password: password) else { loaded = true; return }
        var out: [PageItem] = []
        for i in 0..<d.pageCount {
            if let p = d.page(at: i) {
                out.append(PageItem(page: p, thumb: p.thumbnail(of: CGSize(width: 140, height: 180), for: .mediaBox)))
            }
        }
        items = out
        loaded = true
    }

    private func rotate(_ i: Int) {
        let p = items[i].page
        p.rotation = (p.rotation + 90) % 360
        items[i].thumb = p.thumbnail(of: CGSize(width: 140, height: 180), for: .mediaBox)
        changed = true
    }

    private func save() {
        let out = PDFDocument()
        for (i, it) in items.enumerated() { out.insert(it.page, at: i) }
        if PDFStore.save(out, to: url, password: password) {
            store.reload()
            onSaved()
            dismiss()
        } else {
            failed = true
        }
    }
}

// MARK: - Văn bản nhận dạng được

struct TextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Văn bản trong PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                    } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                }
            }
        }
    }
}

// MARK: - Mật khẩu PDF

struct PasswordSheet: View {
    var onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var p1 = ""
    @State private var p2 = ""

    private var valid: Bool { p1.count >= 4 && p1 == p2 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Mật khẩu (ít nhất 4 ký tự)", text: $p1)
                    SecureField("Nhập lại mật khẩu", text: $p2)
                } footer: {
                    Text(!p2.isEmpty && p1 != p2 ? "Hai mật khẩu chưa khớp." :
                         "Ai mở file PDF này (kể cả trên máy tính) đều phải nhập mật khẩu. Nếu quên mật khẩu sẽ không mở lại được.")
                }
            }
            .navigationTitle("Đặt mật khẩu PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { onSave(p1); dismiss() }.disabled(!valid)
                }
            }
        }
    }
}

struct UnlockView: View {
    var tryUnlock: (String) -> Bool
    @State private var pw = ""
    @State private var wrong = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.doc.fill").font(.system(size: 56)).foregroundStyle(.tint)
            Text("PDF có mật khẩu").font(.title3.bold())
            SecureField("Nhập mật khẩu", text: $pw)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
                .onSubmit { submit() }
            if wrong { Text("Sai mật khẩu").font(.footnote).foregroundColor(.red) }
            Button("Mở khoá") { submit() }
                .glassButton(prominent: true)
                .controlSize(.large)
                .disabled(pw.isEmpty)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func submit() {
        wrong = !tryUnlock(pw)
    }
}

// MARK: - Khoá app

struct LockView: View {
    var onUnlock: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill").font(.system(size: 54)).foregroundStyle(.tint)
                Text("Quét PDF đang khoá").font(.title3.bold())
                Button {
                    Task { await unlock() }
                } label: {
                    Label("Mở khoá", systemImage: "faceid").padding(.horizontal, 10)
                }
                .glassButton(prominent: true)
                .controlSize(.large)
            }
        }
        .task { await unlock() }
    }

    private func unlock() async {
        if await authenticate("Mở khoá Quét PDF") { onUnlock() }
    }
}
