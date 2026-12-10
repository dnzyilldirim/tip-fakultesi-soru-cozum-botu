import SwiftUI
import PDFKit
import Vision

// MARK: - Görsel kapatma kartları (21): not sayfasında etiketlerin üstüne kutu çiz → kart; tekrarda kutular kapalı.
// Kart: cards.kind = "gorsel", front = {"page": n, "rects": [[x, y, w, h], …]} (0–1 arası, sol üst köken), back = not PDF yolu.

struct OccFront: Codable { var page: Int; var rects: [[Double]] }

enum NotePDF {
    static func path(_ noteID: String) -> String { DB.root.appendingPathComponent("files/\(noteID).pdf").path }

    /// Not PDF'i yoksa indirir
    static func ensure(_ noteID: String, done: @escaping (String?) -> Void) {
        let p = path(noteID)
        if FileManager.default.fileExists(atPath: p) { done(p); return }
        let name = DB.shared.query("SELECT note_name FROM chunks WHERE note_id = ? LIMIT 1", [noteID]).first?["note_name"] as? String ?? "not.pdf"
        var got = false
        Backend.run(["download", noteID, name.lowercased().hasSuffix(".pdf") ? name : name + ".pdf"], onEvent: { e in
            if e["type"] as? String == "file", let f = e["path"] as? String { got = true; done(f) }
        }, onExit: { if !got { done(nil) } })
    }

    static func image(_ path: String, page: Int, width: CGFloat = 1400) -> NSImage? {
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)), let pg = doc.page(at: page) else { return nil }
        let b = pg.bounds(for: .mediaBox)
        return pg.thumbnail(of: CGSize(width: width, height: width * b.height / max(1, b.width)), for: .mediaBox)
    }

    static func pageCount(_ path: String) -> Int { PDFDocument(url: URL(fileURLWithPath: path))?.pageCount ?? 0 }
}

struct OcclusionEditor: View {
    @EnvironmentObject var state: AppState
    let noteID: String
    let lesson: String
    @State private var path: String?
    @State private var failed = false
    @State private var page = 0
    @State private var rects: [CGRect] = []       // normalize
    @State private var drag: CGRect?
    @State private var saved = ""
    @State private var img: NSImage?

    var body: some View {
        let hot = Set(state.paraHeat(noteID).filter { $0.count > 0 }.map { $0.page - 1 })
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Şekil/tablo olan sayfada, gizlenecek etiketlerin üstüne fareyle kutu çiz. Tekrarda kutular kapalı gelir.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let p = path { HStack(spacing: 8) {
                    let n = NotePDF.pageCount(p)
                    Button { go(-1) } label: { Image(systemName: "chevron.left") }.disabled(page == 0)
                    Text("s. \(page + 1)/\(n)" + (hot.contains(page) ? " 🔥" : "")).monospacedDigit()
                    Button { go(1) } label: { Image(systemName: "chevron.right") }.disabled(page >= n - 1)
                    Menu("Soru çıkan sayfalar") {
                        ForEach(hot.sorted(), id: \.self) { p in Button("s. \(p + 1)") { page = p; rects = [] } }
                    }.frame(width: 170).disabled(hot.isEmpty)
                    Button { autoBoxes() } label: { Label("Etiketleri bul", systemImage: "text.viewfinder") }
                        .help("Sayfadaki kısa yazıları (şekil etiketleri) otomatik kutular; istemediğin kutuya tıklayıp sil")
                    Button("Geri al") { _ = rects.popLast() }.disabled(rects.isEmpty)
                    Button("Kart olarak kaydet (\(rects.count))") { save() }.glassButton(prominent: true).disabled(rects.isEmpty)
                }.controlSize(.small).padding(.horizontal, 10).padding(.vertical, 5).glassCapsule() }
            }
            if !saved.isEmpty { Text(saved).font(.caption).foregroundStyle(.green) }
            if path != nil, let img {
                GeometryReader { g in
                    let fit = fitRect(img.size, in: g.size)
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: img).resizable().frame(width: fit.width, height: fit.height)
                        ForEach(Array(rects.enumerated()), id: \.offset) { i, r in
                            box(r, fit, Color.orange.opacity(0.85)).onTapGesture { if i < rects.count { rects.remove(at: i) } }
                        }
                        if let d = drag { box(d, fit, Color.orange.opacity(0.4)) }
                    }
                    .frame(width: fit.width, height: fit.height)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 3).onChanged { v in
                        drag = norm(CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y),
                                           width: abs(v.location.x - v.startLocation.x), height: abs(v.location.y - v.startLocation.y)), fit)
                    }.onEnded { _ in
                        if let d = drag, d.width > 0.005, d.height > 0.005 { rects.append(d) }
                        drag = nil
                    })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if failed {
                Text("Not PDF'i açılamadı (Drive bağlantısını kontrol et).").foregroundStyle(.secondary)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .padding(12)
        .onAppear {
            NotePDF.ensure(noteID) { p in path = p; failed = p == nil; if let f = hot.sorted().first { page = f }; render() }
        }
        .onChange(of: page) { _, _ in render() }
    }

    /// Vision ile kısa metin satırları (≤ 4 kelime, ≤ 40 karakter): şekil etiketleri için aday kutular
    func autoBoxes() {
        guard let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let req = VNRecognizeTextRequest()
        req.recognitionLanguages = ["tr-TR", "en-US"]
        req.recognitionLevel = .accurate
        try? VNImageRequestHandler(cgImage: cg).perform([req])
        let found = (req.results ?? []).compactMap { o -> CGRect? in
            guard let t = o.topCandidates(1).first?.string, t.count <= 40, t.split(separator: " ").count <= 4,
                  t.contains(where: \.isLetter) else { return nil }
            let b = o.boundingBox
            return CGRect(x: b.minX - 0.003, y: 1 - b.maxY - 0.003, width: b.width + 0.006, height: b.height + 0.006)
        }
        // Başlık gibi sayfanın üst %12'sindeki satırlar hariç
        rects += found.filter { $0.minY > 0.12 && !rects.contains($0) }
        saved = found.isEmpty ? "Kısa yazı bulunamadı." : "\(found.count) etiket kutulandı; istemediklerine tıkla."
    }

    func render() { img = path.flatMap { NotePDF.image($0, page: page) } }

    func go(_ d: Int) { page += d; rects = []; saved = "" }

    func fitRect(_ img: CGSize, in s: CGSize) -> CGSize {
        let k = min(s.width / max(1, img.width), s.height / max(1, img.height))
        return CGSize(width: img.width * k, height: img.height * k)
    }

    func norm(_ r: CGRect, _ s: CGSize) -> CGRect {
        CGRect(x: r.minX / s.width, y: r.minY / s.height, width: r.width / s.width, height: r.height / s.height)
    }

    func box(_ r: CGRect, _ s: CGSize, _ c: Color) -> some View {
        Rectangle().fill(c).frame(width: r.width * s.width, height: r.height * s.height)
            .offset(x: r.minX * s.width, y: r.minY * s.height)
    }

    func save() {
        guard let p = path else { return }
        let f = OccFront(page: page, rects: rects.map { [$0.minX, $0.minY, $0.width, $0.height] })
        guard let d = try? JSONEncoder().encode(f), let js = String(data: d, encoding: .utf8) else { return }
        DB.shared.exec("INSERT INTO cards (note_id, lesson, chunk_id, kind, front, back, box, due, date) VALUES (?,?,?,?,?,?,1,?,?)",
                       [noteID, lesson, page, "gorsel", js, p, Date().timeIntervalSince1970, Date().timeIntervalSince1970])
        saved = "Kaydedildi: s. \(page + 1), \(rects.count) kutu. Bilgi kartları sekmesinde tekrar sırasına girdi."
        rects = []
        state.studyVersion += 1
    }
}

/// Tekrarda görsel kart: kapalıyken kutular dolu, açınca yalnızca çerçeve
struct OcclusionReview: View {
    let card: Flashcard
    let revealed: Bool
    /// Sırayla sor: hepsi gizli, aktif kutu mavi çerçeveli; tıklayınca açılır, sıradakine geçilir.
    @AppStorage("occSequential") private var sequential = false
    @State private var step = 0
    var body: some View {
        let f = try? JSONDecoder().decode(OccFront.self, from: Data(card.front.utf8))
        if let f, let img = NotePDF.image(card.back, page: f.page) {
            VStack(spacing: 6) {
                HStack {
                    Toggle("Hepsini gizle, sırayla sor", isOn: $sequential.animation(Theme.snappy)).toggleStyle(.switch).controlSize(.small)
                    if sequential && !revealed {
                        Text("\(min(step, f.rects.count))/\(f.rects.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Button("Aç") { step += 1 }.controlSize(.small).keyboardShortcut(.rightArrow, modifiers: [])
                            .disabled(step >= f.rects.count)
                        Button("Baştan") { step = 0 }.controlSize(.small)
                    }
                    Spacer()
                }
                GeometryReader { g in
                    let k = min(g.size.width / max(1, img.size.width), g.size.height / max(1, img.size.height))
                    let s = CGSize(width: img.size.width * k, height: img.size.height * k)
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: img).resizable().frame(width: s.width, height: s.height)
                        ForEach(Array(f.rects.enumerated()), id: \.offset) { i, r in
                            let open = revealed || (sequential && i < step)
                            let active = sequential && !revealed && i == step
                            Rectangle().fill(open ? Color.clear : Color.orange)
                                .overlay(Rectangle().stroke(active ? Color.blue : Color.orange, lineWidth: active ? 4 : 2))
                                .frame(width: r[2] * s.width, height: r[3] * s.height)
                                .offset(x: r[0] * s.width, y: r[1] * s.height)
                                .onTapGesture { if active { step += 1 } }
                        }
                    }
                    .frame(width: s.width, height: s.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onChange(of: card.id) { step = 0 }
        } else {
            Text("Görsel kartın sayfası açılamadı.").foregroundStyle(.secondary)
        }
    }
}
