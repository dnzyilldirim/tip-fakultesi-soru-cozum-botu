import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AVFoundation

/// Sesli özet (28): macOS'un yerleşik Türkçe sesiyle, model ve ağ gerekmez
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    private let synth = AVSpeechSynthesizer()
    @Published var speaking = false
    override init() { super.init(); synth.delegate = self }
    func toggle(_ text: String) {
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate); speaking = false; return }
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "tr-TR")
        u.rate = Float(UserDefaults.standard.object(forKey: "speechRate") as? Double ?? 0.5)
        synth.speak(u); speaking = true
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { DispatchQueue.main.async { self.speaking = false } }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { DispatchQueue.main.async { self.speaking = false } }

    /// Markdown işaretlerini ve tabloları sesli okumaya uygun düz metne çevirir
    static func plain(_ md: String) -> String {
        md.split(separator: "\n").compactMap { l -> String? in
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("|---") || t.hasPrefix("| ---") || t.isEmpty { return nil }
            return t.replacingOccurrences(of: #"[#*_`>|$\\]"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }.joined(separator: ". ")
    }
}

// MARK: - Ders öğrenme sekmesi (19 ders kartı, 20 bilgi kartı, 22 Beni sına, 23 Okurken sor, 24 bağlantılar)
// Modelsiz hesaplar backend/study.py'de; model yalnızca "Model ile…" düğmelerinde (görev modeli: özet).

extension AppState {
    /// study komutunu çalıştırır; tek olay türünü döndürür
    /// Arka plan işi: aynı anahtarla ikinci kez başlamaz; durum jobs[key]'de, bitince jobResult[key]
    func runJob(_ key: String, _ op: String, note: String, _ extra: [String: Any] = [:], onEvent: @escaping ([String: Any]) -> Void = { _ in }) {
        guard jobs[key] == nil else { return }
        jobs[key] = "Başlıyor…"; jobResult[key] = nil
        study(op, note: note, extra) { [weak self] e in
            guard let self else { return }
            switch e["type"] as? String {
            case "status": self.jobs[key] = e["text"] as? String ?? self.jobs[key]
            case "error": self.jobResult[key] = "⚠️ " + (e["text"] as? String ?? "hata")
            case "done": self.jobs[key] = nil; self.studyVersion += 1
            default: break
            }
            onEvent(e)
        }
    }

    func study(_ op: String, note: String?, _ extra: [String: Any] = [:], onEvent: @escaping ([String: Any]) -> Void) {
        var req: [String: Any] = ["op": op, "donem": donem, "modul": modul]
        if let n = note { req["note_id"] = n }
        // Model: yalnızca Opus (kullanıcı isteği). Ders kartı NotebookLM (yoksa Drive notu) referansıyla yazılır.
        if ["card_ai", "explain", "grade_ai"].contains(op) {
            req["participants"] = [["provider": "claude", "model": "opus", "effort": "low"]]
            let sp = sourcePayload
            req["source"] = sp["source"]; req["notebook"] = sp["notebook"]
        }
        if ["make_cards_ai", "card_from_gap"].contains(op) { req["participants"] = taskPayload(.index) }   // Gemini API yoksa/yoğunsa yedek (Hydrogen)
        req.merge(extra) { $1 }
        Backend.run(["study"], input: req, onEvent: onEvent)
    }

    func meta(_ k: String) -> String? { DB.shared.query("SELECT v FROM meta WHERE k = ?", [k]).first?["v"] as? String }
    func setMeta(_ k: String, _ v: String) { DB.shared.exec("INSERT OR REPLACE INTO meta (k, v) VALUES (?, ?)", [k, v]) }

    func openLearn(_ noteID: String, tab: LearnTab) { learnNote = noteID; learnTab = tab.rawValue; section = .ogren }
}

private struct SectionTitle: View {
    let text: String; var note: String = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.headline)
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
        }.padding(.top, 6)
    }
}

private struct Chips: View {
    let items: [String]; var color: Color = .accentColor
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 4, alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, s in
                Text(s).font(.caption).lineLimit(2).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }
}

// MARK: 19 Ders kartı

struct LessonCardView: View {
    @EnvironmentObject var state: AppState
    let noteID: String
    let lesson: String
    @State private var card: [String: Any]?
    @State private var ai: String?
    private var aiRunning: Bool { state.jobs["card:\(noteID)"] != nil }
    private var aiStatus: String { state.jobs["card:\(noteID)"] ?? "" }
    @ObservedObject private var speaker = Speaker.shared

    /// Sesli okuma metni: model kartı varsa o, yoksa modelsiz kartın hedefleri + en çok çıkan noktalar + kısaltmalar
    func spoken() -> String {
        if let ai { return Speaker.plain(ai) }
        guard let c = card else { return "" }
        var parts = ["\(lesson)."]
        let obj = (c["objectives"] as? [String]).flatMap { $0.isEmpty ? nil : $0 } ?? (c["headings"] as? [String] ?? [])
        if !obj.isEmpty { parts.append("Konular: " + obj.prefix(8).joined(separator: ". ")) }
        let top = c["top"] as? [[String: Any]] ?? []
        for (i, t) in top.enumerated() { parts.append("En çok çıkan \(i + 1). nokta, \(t["count"] as? Int ?? 0) soru: \(t["text"] as? String ?? "")") }
        let ab = c["abbreviations"] as? [[String: String]] ?? []
        if !ab.isEmpty { parts.append("Kısaltmalar: " + ab.prefix(10).map { "\($0["abbr"] ?? ""), \($0["long"] ?? "")" }.joined(separator: ". ")) }
        return parts.joined(separator: " ")
    }

    var compact = false     // soru çalışmasında yan panel
    @AppStorage("examOnlyCard") private var examOnly = false

    /// Sadece sınav modu: yalnızca 3 (Frekans/kalıplar), 4 (Tetikleyiciler) ve 5'teki "Altın Kural"
    static func examOnly(_ md: String) -> String {
        let parts = md.components(separatedBy: "\n### ")
        var out: [String] = []
        for (i, p0) in parts.enumerated() {
            let p = i == 0 ? p0.replacingOccurrences(of: "### ", with: "", options: .anchored) : p0
            if p.hasPrefix("3.") || p.hasPrefix("4.") { out.append("### " + p) }
            if p.hasPrefix("5."), let r = p.range(of: "Altın Kural") {
                let start = p[..<r.lowerBound].lastIndex(of: "\n") ?? p.startIndex
                out.append("### Sınavın Altın Kuralı\n" + p[start...].trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return out.isEmpty ? md : out.joined(separator: "\n\n")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if compact { Text(AppState.shortLesson(lesson)).font(.headline).lineLimit(2) }
                    Spacer()
                    if aiRunning { ProgressView().controlSize(.small); Text(aiStatus).font(.caption).foregroundStyle(.secondary) }
                    if ai != nil {
                        Toggle(isOn: $examOnly) { Label("Sadece sınav", systemImage: "bolt") }
                            .toggleStyle(.button).controlSize(compact ? .small : .regular)
                            .help("Hızlı tekrar: yalnızca çıkmış kalıpları, tetikleyici kelimeleri ve Altın Kural'ı göster")
                    }
                    Button { runAI() } label: { Label(ai == nil ? "Kartı oluştur" : "Yenile", systemImage: "sparkles") }
                        .disabled(aiRunning).controlSize(compact ? .small : .regular)
                        .help("5 aşamalı ders kartı: NotebookLM ders notu + bu dersin çıkmışları → Opus. Bir kez üretilir, kaydedilir.")
                    Button { Speaker.shared.toggle(spoken()) } label: { Image(systemName: speaker.speaking ? "stop.fill" : "speaker.wave.2") }
                        .disabled(card == nil && ai == nil).help("Sesli dinle")
                    if !compact {
                        Button { state.openHeatmap(noteID: noteID); state.openNoteWithHeat(noteID, lesson: lesson, page: nil) } label: { Image(systemName: "doc.richtext") }
                            .help("Notu ısı haritasıyla aç")
                    }
                }
                if let ai {
                    MarkdownView(markdown: examOnly ? Self.examOnly(ai) : ai, compact: compact).frame(minHeight: compact ? 420 : 560)
                } else if !aiRunning {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Bu ders için henüz kart yok.").font(.headline)
                        Text("\"Kartı oluştur\": ders notu (NotebookLM) ve bu dersin son 4 yıldaki çıkmışlarıyla, çözüm ekranındaki 5 aşamalı yapıda bir ders kartı yazılır.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if let c = card, !compact {
                    DisclosureGroup("Otomatik çıkarılanlar (modelsiz): en çok çıkan noktalar, kısaltmalar, terimler") {
                        VStack(alignment: .leading, spacing: 8) { modelless(c) }.padding(.top, 6)
                    }
                    .font(.callout)
                }
            }
            .padding(compact ? 12 : 20).frame(maxWidth: 920, alignment: .leading)
        }
        .onDisappear { if speaker.speaking { Speaker.shared.toggle("") } }
        .onChange(of: state.studyVersion) { _, _ in ai = state.meta("cardai_\(noteID)") ?? state.jobResult["card:\(noteID)"] }
        .onAppear {
            ai = state.meta("cardai_\(noteID)")
            // Kart yoksa model hazırsa kendiliğinden oluşturulur (bir kez; sonra kayıtlı kart açılır)
            // Kart yoksa ya da yarım kalmışsa (5. başlık yok: ret/kesilme) yeniden yazılır
            if ai == nil || !(ai ?? "").contains("### 5"), !aiRunning, !state.availableProviders.isEmpty { runAI() }
            if !compact { state.study("card", note: noteID) { e in if e["type"] as? String == "card" { card = e["data"] as? [String: Any] } } }
        }
    }

    @ViewBuilder func modelless(_ c: [String: Any]) -> some View {
        let objectives = c["objectives"] as? [String] ?? []
        let heads = c["headings"] as? [String] ?? []
        let top = c["top"] as? [[String: Any]] ?? []
        let abbr = c["abbreviations"] as? [[String: String]] ?? []
        let correct = c["correct"] as? [[String: Any]] ?? []
        let rivals = c["rivals"] as? [String] ?? []
        Text("Modelsiz kart: notun metni ve bu derse eşlenen \(c["questions"] as? Int ?? 0) çıkmış sorudan çıkarıldı.")
            .font(.caption).foregroundStyle(.secondary)
        SectionTitle(text: "1. Öğrenme hedefleri", note: objectives.isEmpty ? "notta hedef bölümü yok · konu başlıkları" : "nottan")
        ForEach(Array((objectives.isEmpty ? heads : objectives).enumerated()), id: \.offset) { _, s in Text("• " + s).font(.callout) }
        SectionTitle(text: "2. Karşılaştırma", note: "sorularda birbiriyle yarışan şıklar · tablo için \"Model ile tam kart\"")
        if rivals.isEmpty { Text("Yeterli şık verisi yok.").font(.callout).foregroundStyle(.secondary) } else { Chips(items: rivals, color: .purple) }
        SectionTitle(text: "3. En çok çıkan 5 nokta", note: "paragraf başına benzersiz soru")
        ForEach(Array(top.enumerated()), id: \.offset) { i, t in TopPoint(i: i + 1, t: t, noteID: noteID, lesson: lesson) }
        if top.isEmpty { Text("Bu derse eşlenmiş soru yok.").font(.callout).foregroundStyle(.secondary) }
        SectionTitle(text: "4. Kısaltmalar", note: "nottaki \"ABC (açılım)\" kalıplarından")
        if abbr.isEmpty { Text("Bulunamadı.").font(.callout).foregroundStyle(.secondary) }
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
            ForEach(Array(abbr.enumerated()), id: \.offset) { _, a in
                GridRow { Text(a["abbr"] ?? "").font(.callout.monospaced().weight(.semibold)); Text(a["long"] ?? "").font(.callout) }
            }
        }
        SectionTitle(text: "5. Çıkmışlarda doğru cevap olanlar", note: "cevap anahtarı ya da kayıtlı çözümden")
        if correct.isEmpty { Text("Bu ders için cevabı bilinen soru yok (anahtar yok, çözülmemiş).").font(.callout).foregroundStyle(.secondary) }
        ForEach(Array(correct.enumerated()), id: \.offset) { _, q in
            VStack(alignment: .leading, spacing: 1) {
                Text(q["stem"] as? String ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Text("→ " + (q["answer"] as? String ?? "")).font(.callout.weight(.medium))
            }
        }
        SectionTitle(text: "Anahtar terimler")
        Chips(items: c["terms"] as? [String] ?? [])
    }

    func runAI() {
        let hints = ((card?["top"] as? [[String: Any]]) ?? []).map { "\($0["text"] as? String ?? "") (\($0["count"] as? Int ?? 0) soru)" }.joined(separator: " | ")
        let st = state, nid = noteID
        // Sekme değişse de sürer; sonuç meta'ya yazılır, görünüm studyVersion ile tazelenir
        state.runJob("card:\(nid)", "card_ai", note: nid, ["lesson": lesson, "hints": hints]) { e in
            if e["type"] as? String == "markdown", let a = e["markdown"] as? String { st.setMeta("cardai_\(nid)", a) }
        }
    }
}

private struct TopPoint: View {
    @EnvironmentObject var state: AppState
    let i: Int; let t: [String: Any]; let noteID: String; let lesson: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(i)").font(.callout.weight(.bold)).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(t["text"] as? String ?? "").font(.callout).textSelection(.enabled)
                HStack(spacing: 8) {
                    Text("\(t["count"] as? Int ?? 0) soru").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    Text((t["years"] as? [String] ?? []).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    Button("s. \(t["page"] as? Int ?? 0)") {
                        state.openHeatmap(noteID: noteID); state.openNoteWithHeat(noteID, lesson: lesson, page: t["page"] as? Int)
                    }.buttonStyle(.link).font(.caption)
                }
            }
        }
    }
}

// MARK: 20 Bilgi kartları (Leitner + Anki)

struct Flashcard: Identifiable { let id: Int; let front: String; let back: String; let lesson: String; var box: Int; let due: Double; var kind = "cloze" }

extension AppState {
    static let leitnerDays: [Double] = [0, 1, 2, 4, 8, 16, 30]   // kutu → gün

    func cards(note: String?, dueOnly: Bool) -> [Flashcard] {
        var sql = "SELECT c.id, c.front, c.back, c.lesson, c.box, c.due, c.kind FROM cards c"
        var args: [Any?] = []
        if let n = note { sql += " WHERE c.note_id = ?"; args.append(n) }
        else { sql += " WHERE c.note_id IN (SELECT DISTINCT note_id FROM chunks WHERE donem = ? AND modul = ?)"; args += [donem, modul] }
        if dueOnly { sql += " AND (c.due IS NULL OR c.due <= ?)"; args.append(Date().timeIntervalSince1970) }
        return DB.shared.query(sql + " ORDER BY c.due, c.id", args).map {
            Flashcard(id: $0["id"] as? Int ?? 0, front: $0["front"] as? String ?? "", back: $0["back"] as? String ?? "",
                      lesson: $0["lesson"] as? String ?? "", box: $0["box"] as? Int ?? 1, due: $0["due"] as? Double ?? 0,
                      kind: $0["kind"] as? String ?? "cloze")
        }
    }

    /// grade: 0 bilmedim (kutu 1, 10 dk sonra), 1 zor (kutu aynı, 1 gün), 2 bildim (kutu +1)
    /// FSRS önizleme: Bilmedim / Zor / Bildim için bir sonraki tekrar ("10dk", "3g" …)
    func reviewPreview(_ c: Flashcard) -> [String] {
        let r = DB.shared.query("SELECT stab, diff, last FROM cards WHERE id = ?", [c.id]).first ?? [:]
        let prev = (r["stab"] as? Double).map { FSRS.State(stab: $0, diff: r["diff"] as? Double ?? 5, last: r["last"] as? Double ?? 0) }
        let now = Date().timeIntervalSince1970
        return (1...3).map { g in
            let sec = FSRS.next(prev, grade: g, now: now).1 - now
            return sec < 3600 ? "\(Int(sec / 60))dk" : sec < 86400 * 30 ? "\(Int((sec / 86400).rounded()))g" : "\(Int((sec / 86400 / 30).rounded()))ay"
        }
    }

    /// Son tekrarı geri al (yanlış tuşlama)
    func undoReview() {
        guard let u = lastReview else { return }
        DB.shared.exec("UPDATE cards SET box = ?, due = ?, stab = ?, diff = ?, last = ? WHERE id = ?", [u.box, u.due, u.stab, u.diff, u.last, u.id])
        lastReview = nil
        studyVersion += 1
    }

    func review(_ c: Flashcard, grade: Int) {
        if let o = DB.shared.query("SELECT box, due, stab, diff, last FROM cards WHERE id = ?", [c.id]).first {
            lastReview = UndoReview(id: c.id, box: o["box"] as? Int ?? 1, due: o["due"] as? Double ?? 0,
                                    stab: o["stab"] as? Double, diff: o["diff"] as? Double, last: o["last"] as? Double)
        }
        // FSRS: kararlılık/zorluk; kutu yalnızca gösterim için (1 = yeni/unutulan)
        let box = grade == 0 ? 1 : grade == 1 ? c.box : min(6, c.box + 1)
        let r = DB.shared.query("SELECT stab, diff, last FROM cards WHERE id = ?", [c.id]).first ?? [:]
        let prev = (r["stab"] as? Double).map { FSRS.State(stab: $0, diff: r["diff"] as? Double ?? 5, last: r["last"] as? Double ?? 0) }
        let (st, due) = FSRS.next(prev, grade: grade + 1)
        DB.shared.exec("UPDATE cards SET box = ?, due = ?, stab = ?, diff = ?, last = ? WHERE id = ?", [box, due, st.stab, st.diff, st.last, c.id])
        studyVersion += 1
    }

    /// Anki "Cloze" not türü: boşluk {{c1::…}}; ikinci alan ders adı
    func exportAnki(_ list: [Flashcard]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "bilgi-kartlari-d\(donem)m\(modul).txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let clean = { (s: String) in s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        var out = "#separator:tab\n#html:false\n#notetype:Cloze\n#tags column:3\n"
        for c in list where c.kind == "cloze" || c.kind == "ai" {
            let text = clean(c.front).replacingOccurrences(of: #"_{3,}"#, with: "{{c1::\(clean(c.back))}}", options: .regularExpression)
            out += "\(text)\t\(clean(c.lesson))\tD\(donem)M\(modul)\n"
        }
        try? out.write(to: url, atomically: true, encoding: .utf8)
    }
}

struct FlashcardsView: View {
    @EnvironmentObject var state: AppState
    let noteID: String
    let lesson: String
    @State private var allModule = false
    @State private var showBack = false
    private var busy: Bool { state.jobs["cards:\(noteID)"] != nil }
    private var status: String { state.jobs["cards:\(noteID)"] ?? state.jobResult["cards:\(noteID)"] ?? "" }

    var body: some View {
        let _ = state.studyVersion
        let scope = allModule ? nil : noteID
        let all = state.cards(note: scope, dueOnly: false)
        let due = state.cards(note: scope, dueOnly: true)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("", selection: $allModule) { Text("Bu ders").tag(false); Text("Tüm modül").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                Text("\(all.count) kart · \(due.count) tekrar bekliyor").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { generate() } label: { Label("Bu dersten kart üret", systemImage: "wand.and.stars") }.disabled(busy)
                    .help("Modelsiz: soru çıkmış paragraflardan, sorularda geçen ayırt edici terim ya da birimli sayı boşluk yapılır (en fazla 40)")
                Button { state.exportAnki(all) } label: { Label("Anki'ye aktar", systemImage: "square.and.arrow.up") }.disabled(all.isEmpty)
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
            Divider()
            if state.lastReview != nil {
                Button("Son tekrarı geri al") { state.undoReview(); showBack = false }.keyboardShortcut("z", modifiers: .command)
                    .controlSize(.small).buttonStyle(.borderless)
            }
            if let c = due.first {
                VStack(spacing: 14) {
                    Text("Kutu \(c.box) · \(c.lesson)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if c.kind == "gorsel" { OcclusionReview(card: c, revealed: showBack).frame(maxWidth: 760, maxHeight: 520) }
                    else {
                        Text(showBack ? c.front.replacingOccurrences(of: #"_{3,}"#, with: "【\(c.back)】", options: .regularExpression) : c.front)
                            .font(.title3).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: 720)
                    }
                    if showBack {
                        let pv = state.reviewPreview(c)
                        GlassGroup(spacing: 12) {
                            ForEach(Array(["Bilmedim", "Zor", "Bildim"].enumerated()), id: \.offset) { g, t in
                                VStack(spacing: 2) {
                                    Text(pv[g]).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    Button { next(c, g) } label: { Text(t).frame(minWidth: 70) }
                                        .keyboardShortcut(KeyEquivalent(Character("\(g + 1)")), modifiers: [])
                                        .glassButton(prominent: g == 2).tint(g == 0 ? .red : g == 1 ? .orange : .accentColor).controlSize(.large)
                                }
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                        Text("1 · 2 · 3 tuşları; üstte bir sonraki tekrar (FSRS). ⌘Z: son tekrarı geri al.").font(.caption2).foregroundStyle(.secondary)
                    } else {
                        Button { withAnimation(Theme.snappy) { showBack = true } } label: { Text("Cevabı göster").frame(minWidth: 120) }
                            .keyboardShortcut(.space, modifiers: []).glassButton(prominent: true).controlSize(.large)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    Text(all.isEmpty ? "Henüz kart yok." : "Bugünlük tekrar bitti 🎉").font(.headline)
                    Text(all.isEmpty ? "\"Bu dersten kart üret\" ile soru çıkmış paragraflardan boşluk doldurma kartları oluştur." :
                            "Sonraki kart: \(Date(timeIntervalSince1970: all.map(\.due).min() ?? 0).formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            DisclosureGroup("Tüm kartlar (\(all.count))") {
                List(all) { c in
                    HStack { Text(c.front).font(.caption).lineLimit(2); Spacer(); Text(c.back).font(.caption.weight(.semibold)); Text("k\(c.box)").font(.caption2).foregroundStyle(.secondary) }
                        .contextMenu { Button("Sil") { DB.shared.exec("DELETE FROM cards WHERE id = ?", [c.id]); state.studyVersion += 1 } }
                }.frame(height: 200)
            }
        }
        .padding(14)
    }

    func next(_ c: Flashcard, _ g: Int) { state.review(c, grade: g); showBack = false }

    func generate() {
        // Model varsa (Gemini API ya da bağlı bir model) model kartları; yoksa modelsiz. Sekme değişse de sürer.
        let ai = !state.availableProviders.isEmpty || FileManager.default.fileExists(atPath: GeminiKeyRow.url.path)
        let st = state, key = "cards:\(noteID)"
        state.runJob(key, ai ? "make_cards_ai" : "make_cards", note: noteID, ["lesson": lesson]) { e in
            if e["type"] as? String == "cards" { st.jobResult[key] = "\(e["added"] as? Int ?? 0) yeni kart eklendi." }
        }
    }
}

// MARK: 22 Beni sına

struct QuizView: View {
    @EnvironmentObject var state: AppState
    let noteID: String
    let lesson: String
    @State private var items: [[String: Any]] = []
    @State private var loaded = false
    @State private var i = 0
    @State private var answer = ""
    @State private var result: [String: Any]?
    @State private var ai: String?
    @State private var aiRunning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !loaded { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if items.isEmpty { Text("Bu ders için soru üretilemedi (eşlenmiş soru yok).").foregroundStyle(.secondary).padding() }
            else {
                let it = items[i]
                HStack {
                    Text("Soru \(i + 1)/\(items.count)").font(.caption.weight(.semibold))
                    Text((it["kind"] as? String) == "cikmis" ? "çıkmış sorunun şıksız hâli \((it["year"] as? String).map { "· \($0)" } ?? "")" : "paragraftan")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Önceki") { go(-1) }.disabled(i == 0)
                    Button("Sonraki") { go(1) }.disabled(i == items.count - 1)
                }
                Text(it["question"] as? String ?? "").font(.title3).textSelection(.enabled)
                TextEditor(text: $answer).font(.body).frame(minHeight: 110).border(Color.secondary.opacity(0.3))
                HStack {
                    Button("Değerlendir") { grade(it) }.buttonStyle(.borderedProminent).disabled(answer.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button { gradeAI(it) } label: { Label("Model ile değerlendir", systemImage: "sparkles") }.disabled(answer.isEmpty || aiRunning)
                    if aiRunning { ProgressView().controlSize(.small) }
                    Spacer()
                    Text("Modelsiz puan: beklenen anahtar terimlerin cevapta geçme oranı (%70) + paragrafla örtüşme (%30).").font(.caption2).foregroundStyle(.secondary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let r = result { resultView(r, it) }
                        if let ai {
                            MarkdownView(markdown: ai).frame(minHeight: 260)
                            // Eksik kalan bilgi doğrudan FSRS kuyruğuna
                            let key = "gap:\(noteID):\(i)"
                            HStack {
                                Button {
                                    let st = state
                                    state.runJob(key, "card_from_gap", note: noteID, ["lesson": lesson, "question": it["question"] ?? "",
                                        "expected": it["expected"] ?? "", "answer": answer, "review": ai]) { e in
                                        if e["type"] as? String == "cards" { st.jobResult[key] = "\(e["added"] as? Int ?? 0) bilgi kartı eklendi (Bilgi kartları sekmesinde)." }
                                    }
                                } label: { Label("Eksik noktayı bilgi kartı yap", systemImage: "rectangle.stack.badge.plus") }
                                    .disabled(state.jobs[key] != nil)
                                if let st = state.jobs[key] ?? state.jobResult[key] { Text(st).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .onAppear {
            state.study("quiz", note: noteID) { e in
                if e["type"] as? String == "quiz" { items = e["items"] as? [[String: Any]] ?? [] }
                if e["type"] as? String == "done" { loaded = true }
            }
        }
    }

    @ViewBuilder func resultView(_ r: [String: Any], _ it: [String: Any]) -> some View {
        let score = r["score"] as? Int ?? 0
        HStack {
            Text("%\(score)").font(.title.weight(.bold)).foregroundStyle(score >= 70 ? .green : score >= 40 ? .orange : .red)
            VStack(alignment: .leading) {
                if let h = r["hit"] as? [String], !h.isEmpty { Text("Değindiklerin: " + h.joined(separator: ", ")).font(.callout) }
                if let m = r["miss"] as? [String], !m.isEmpty { Text("Eksik: " + m.joined(separator: ", ")).font(.callout).foregroundStyle(.orange) }
            }
        }
        Text("Beklenen").font(.caption.weight(.semibold))
        Text(it["expected"] as? String ?? "").font(.callout).textSelection(.enabled)
        DisclosureGroup("Not paragrafı (s. \(it["page"] as? Int ?? 0))") {
            Text(r["paragraph"] as? String ?? "").font(.callout).textSelection(.enabled)
        }
    }

    func go(_ d: Int) { i += d; answer = ""; result = nil; ai = nil }

    func grade(_ it: [String: Any]) {
        state.study("grade", note: noteID, ["idx": it["idx"] ?? 0, "answer": answer, "terms": it["terms"] ?? []]) { e in
            if e["type"] as? String == "grade" {
                result = e
                // Model varsa anlam değerlendirmesi kendiliğinden (terim saymak anlamı ölçmez)
                let can = !state.availableProviders.isEmpty || FileManager.default.fileExists(atPath: GeminiKeyRow.url.path)
                if can, ai == nil, !aiRunning { gradeAI(it) }
            }
        }
    }

    func gradeAI(_ it: [String: Any]) {
        aiRunning = true
        let para = result?["paragraph"] as? String ?? ""
        state.study("grade_ai", note: noteID, ["question": it["question"] ?? "", "expected": it["expected"] ?? "", "answer": answer, "text": para]) { e in
            switch e["type"] as? String {
            case "markdown": ai = e["markdown"] as? String
            case "error": ai = "⚠️ " + (e["text"] as? String ?? "")
            case "done": aiRunning = false
            default: break
            }
        }
        if result == nil { grade(it) }
    }
}

// MARK: 23 Okurken sor

struct ReadAskView: View {
    @EnvironmentObject var state: AppState
    let noteID: String
    let lesson: String
    @State private var sel: Int?
    @State private var info: [String: Any]?
    @State private var ask = ""
    @State private var answer: String?
    @State private var running = false

    var body: some View {
        let paras = state.paraHeat(noteID)
        let maxN = max(1, paras.map(\.count).max() ?? 1)
        HStack(spacing: 0) {
            List(paras, selection: $sel) { p in
                HStack(alignment: .top, spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(p.count > 0 ? heat(Double(p.count) / Double(maxN)) : Color.secondary.opacity(0.15)).frame(width: 4)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.text.replacingOccurrences(of: "\n", with: " ")).font(.callout).lineLimit(4)
                        Text("s. \(p.page)" + (p.count > 0 ? " · \(p.count) soru" : "")).font(.caption2).foregroundStyle(.secondary)
                    }
                }.tag(Optional(p.id))
            }
            .listStyle(.plain).frame(minWidth: 320, idealWidth: 420)
            Divider()
            ScrollView {
                if let s = sel, let p = paras.first(where: { $0.id == s }) { detail(p) }
                else { Text("Soldan bir paragraf seç: soruları, terimleri, diğer derslerdeki karşılıkları ve açıklaması burada.").foregroundStyle(.secondary).padding() }
            }
            .frame(minWidth: 360)
        }
        .onChange(of: sel) { _, s in
            info = nil; answer = nil; ask = ""
            guard let s else { return }
            state.study("paragraph", note: noteID, ["idx": s]) { e in if e["type"] as? String == "paragraph" { info = e } }
        }
    }

    @ViewBuilder func detail(_ p: AppState.ParaHeat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(p.text).font(.callout).textSelection(.enabled)
            HStack {
                TextField("Bu paragrafla ilgili sor (boş bırakırsan açıklar)…", text: $ask).textFieldStyle(.roundedBorder).onSubmit { explain(p) }
                Button { explain(p) } label: { Label("Açıkla", systemImage: "sparkles") }.disabled(running)
                if running { ProgressView().controlSize(.small) }
            }
            if let a = answer { MarkdownView(markdown: a).frame(minHeight: 220) }
            if !p.qids.isEmpty {
                Text("Bu paragraftan çıkan sorular (\(p.count))").font(.headline)
                FlowChips(items: state.paraQuestions(p.qids)) { state.openRelated($0) }
            }
            if let i = info {
                if let t = i["terms"] as? [String], !t.isEmpty { Text("Anahtar terimler").font(.headline); Chips(items: t) }
                if let a = i["abbreviations"] as? [[String: String]], !a.isEmpty {
                    Text("Kısaltmalar").font(.headline)
                    ForEach(Array(a.enumerated()), id: \.offset) { _, x in Text("\(x["abbr"] ?? ""): \(x["long"] ?? "")").font(.callout) }
                }
                if let r = i["related"] as? [[String: Any]], !r.isEmpty {
                    Text("Diğer derslerde aynı konu").font(.headline)
                    ForEach(Array(r.enumerated()), id: \.offset) { _, x in
                        Button { state.learnNote = x["note_id"] as? String } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("M\(x["modul"] as? Int ?? 0) · \(x["lesson"] as? String ?? "")").font(.caption.weight(.semibold))
                                Text(x["text"] as? String ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
    }

    func explain(_ p: AppState.ParaHeat) {
        running = true; answer = nil
        state.study("explain", note: noteID, ["lesson": lesson, "text": p.text, "ask": ask]) { e in
            switch e["type"] as? String {
            case "markdown": answer = e["markdown"] as? String
            case "error": answer = "⚠️ " + (e["text"] as? String ?? "")
            case "done": running = false
            default: break
            }
        }
    }
}

// MARK: 24 Dersler arası bağlantılar

struct LinksView: View {
    @EnvironmentObject var state: AppState
    let noteID: String
    @State private var allModule = false
    @State private var items: [[String: Any]]?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("", selection: $allModule) { Text("Bu ders").tag(false); Text("Tüm modül").tag(true) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 200)
                Spacer()
                Text("Benzerlik: iki dersin notlarındaki ayırt edici terimlerin örtüşmesi (tüm dönem). Önkoşul: daha önceki modül ya da aynı branşta daha önceki oturum.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 460, alignment: .trailing)
            }
            if let items {
                if items.isEmpty { Text("Belirgin bağlantı bulunamadı.").foregroundStyle(.secondary) }
                List(Array(items.enumerated()), id: \.offset) { _, x in LinkRow(x: x, showSource: allModule) }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .padding(12)
        .onAppear(perform: load)
        .onChange(of: allModule) { _, _ in load() }
    }

    func load() {
        items = nil
        state.study("links", note: allModule ? nil : noteID) { e in if e["type"] as? String == "links" { items = e["items"] as? [[String: Any]] ?? [] } }
    }
}

private struct LinkRow: View {
    @EnvironmentObject var state: AppState
    let x: [String: Any]; let showSource: Bool
    var body: some View {
        let score = x["score"] as? Double ?? 0
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(heat(min(1, score * 2.5))).frame(width: 50 * min(1, score * 2.5) + 4, height: 6).padding(.top, 6)
            VStack(alignment: .leading, spacing: 2) {
                if showSource { Text(x["a_lesson"] as? String ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                HStack {
                    if x["prereq"] as? Bool == true {
                        Text("önce oku").font(.caption2.weight(.semibold)).padding(.horizontal, 5).background(.orange.opacity(0.25), in: Capsule())
                    }
                    Text("M\(x["b_modul"] as? Int ?? 0) · \(x["b_lesson"] as? String ?? "")").font(.callout).lineLimit(1)
                }
                Text("Ortak: " + (x["shared"] as? [String] ?? []).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Aç") { state.learnNote = x["b"] as? String; state.learnTab = LearnTab.card.rawValue }.controlSize(.small)
        }
    }
}
