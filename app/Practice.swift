import SwiftUI

// MARK: - Soru çalışması sekmesi: 11 önce kendin çöz, 12 hata türü, 13 aralıklı tekrar (Leitner), 14 istatistik, 27 deneme.
// Sorular indeksten (questions + mappings); doğru cevap: PDF cevap anahtarı, yoksa kayıtlı çözümün şıkkı, yoksa kendin işaretlersin.

struct PQ: Identifiable, Hashable {
    let id: String          // qid
    let examID: String, examName: String, year: String, qIndex: Int
    let noteID: String?, lesson: String
    let stem: String
    let options: [(String, String)]
    let key: String?        // doğru şık (bilinmiyorsa nil)
    let keySource: String   // "anahtar" | "çözüm" | ""
    static func == (a: PQ, b: PQ) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
    var related: AppState.Related { .init(id: id, kind: "", examID: examID, examName: examName, examYear: year, qIndex: qIndex, label: "") }
}

enum ErrorType: String, CaseIterable { case bilmiyordum, ikiSik = "iki_sik", dikkatsizlik
    var title: String { self == .bilmiyordum ? "Bilmiyordum" : self == .ikiSik ? "İki şık arasında kaldım" : "Dikkatsizlik" }
}

extension AppState {
    /// "… A) x B) y …" → kök + şıklar (A'dan başlayıp sırayla en az 3 şık)
    /// Modelin böldüğü şıklar (qopts tablosu; yoksa boş)
    static var fixedOptions: [String: (String, [(String, String)])] {
        var out: [String: (String, [(String, String)])] = [:]
        for r in DB.shared.query("SELECT qid, stem, opts FROM qopts") {
            guard let id = r["qid"] as? String, let js = (r["opts"] as? String)?.data(using: .utf8),
                  let d = try? JSONSerialization.jsonObject(with: js) as? [String: String], d.count >= 3 else { continue }
            out[id] = (r["stem"] as? String ?? "", d.keys.sorted().map { ($0, d[$0]!) })
        }
        return out
    }

    static func splitOptions(_ text: String) -> (String, [(String, String)]) {
        let re = try! NSRegularExpression(pattern: #"(?:^|\n|\s)\(?([A-Ea-e])\s?[\)\.\-:]\s*"#)
        let ns = text as NSString
        var marks: [(String, NSRange)] = []
        var want: Character = "A"
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let l = ns.substring(with: m.range(at: 1)).uppercased()
            if l == String(want) { marks.append((l, m.range)); want = Character(UnicodeScalar(want.unicodeScalars.first!.value + 1)!) }
        }
        let clean = { (s: String) in s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        guard marks.count >= 3 else { return (clean(text), []) }
        var opts: [(String, String)] = []
        for (i, (l, r)) in marks.enumerated() {
            let start = r.location + r.length
            let end = i + 1 < marks.count ? marks[i + 1].1.location : ns.length
            opts.append((l, clean(ns.substring(with: NSRange(location: start, length: max(0, end - start))))))
        }
        return (clean(ns.substring(to: marks[0].1.location)), opts)
    }

    /// Modülün çalışılabilir soruları (aynı soru bir kez; başka modül/notta karşılığı yok olanlar hariç)
    func practicePool(note: String? = nil) -> [PQ] {
        // Isı haritasıyla aynı küme (solid): son 4 yıl, final/büt ve derlemeler yok, aynı soru bir kez
        var sql = """
            SELECT q.id, q.exam_id, q.exam_name, q.exam_year, q.q_index, q.text, q.answer_key, q.key_src, m.note_id, m.lesson,
                   (SELECT s.answer FROM solutions s WHERE s.qid = q.id) AS sol, m.uq
            FROM solid m JOIN questions q ON q.id = m.qid
            WHERE m.donem = ? AND m.modul = ? AND length(q.text) > 30
            """
        var args: [Any?] = [donem, modul]
        if let n = note { sql += " AND m.note_id = ?"; args.append(n) }
        let fixed = Self.fixedOptions
        var seen = Set<String>()
        return DB.shared.query(sql + " GROUP BY m.uq ORDER BY q.exam_year DESC, q.exam_id, q.q_index", args).compactMap { r in
            let id = r["id"] as? String ?? ""
            guard seen.insert(id).inserted else { return nil }
            var (stem, opts) = Self.splitOptions(r["text"] as? String ?? "")
            // Kuralla ayrılamayan sorular: modelin böldüğü kök/şıklar (qopts) varsa onlar
            if opts.count < 4, let id = r["id"] as? String, let fx = fixed[id] { (stem, opts) = fx }
            let k = (r["answer_key"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(1)).uppercased() }
            let s = (r["sol"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(1)).uppercased() }
            // Öncelik (kullanıcı kararı): 5 aşamalı çözüm (NotebookLM dâhil) → PDF/özgün anahtar → model cevabı
            let src = r["key_src"] as? String
            let pick: (String, String)? = s != nil ? (s!, "çözüm")
                : k != nil ? (k!, src == "model" ? "model cevabı" : src == "cozum" ? "çözüm" : "anahtar") : nil
            return PQ(id: id, examID: r["exam_id"] as? String ?? "", examName: r["exam_name"] as? String ?? "", year: r["exam_year"] as? String ?? "",
                      qIndex: r["q_index"] as? Int ?? 0, noteID: r["note_id"] as? String, lesson: r["lesson"] as? String ?? "",
                      stem: stem, options: opts, key: pick?.0, keySource: pick?.1 ?? "")
        }
    }

    /// Denemesi yapılmış sorular ve son sonuçları
    func lastAttempts() -> [String: Int?] {
        var d: [String: Int?] = [:]
        for r in DB.shared.query("SELECT qid, correct FROM attempts ORDER BY date") { d[r["qid"] as? String ?? ""] = r["correct"] as? Int }
        return d
    }

    /// Denemeyi kaydeder ve soruyu Leitner kutusuna koyar (doğru: kutu +1; yanlış: kutu 1, ertesi gün)
    func recordAttempt(_ q: PQ, choice: String?, correct: Bool?, seconds: Double, error: ErrorType?, mode: String) {
        DB.shared.exec("INSERT INTO attempts (qid, choice, correct, seconds, error_type, date, mode) VALUES (?,?,?,?,?,?,?)",
                       [q.id, choice, correct.map { $0 ? 1 : 0 }, seconds, error?.rawValue, Date().timeIntervalSince1970, mode])
        if let c = correct {
            // FSRS: doğru = Bildim (iki şık arasında kaldıysa Zor), yanlış = Bilmedim (ertesi gün tekrar)
            let r = DB.shared.query("SELECT box, stab, diff, last FROM qreview WHERE qid = ?", [q.id]).first ?? [:]
            let box = r["box"] as? Int ?? 0
            let nb = c ? min(6, box + 1) : 1
            let prev = (r["stab"] as? Double).map { FSRS.State(stab: $0, diff: r["diff"] as? Double ?? 5, last: r["last"] as? Double ?? 0) }
            let (st, due0) = FSRS.next(prev, grade: c ? (error == .ikiSik ? 2 : 3) : 1)
            let due = c ? due0 : Date().timeIntervalSince1970 + 86400
            DB.shared.exec("INSERT OR REPLACE INTO qreview (qid, box, due, last, stab, diff) VALUES (?,?,?,?,?,?)",
                           [q.id, nb, due, st.last, st.stab, st.diff])
        }
        studyVersion += 1
    }

    func setErrorType(_ qid: String, _ e: ErrorType) {
        DB.shared.exec("UPDATE attempts SET error_type = ? WHERE id = (SELECT MAX(id) FROM attempts WHERE qid = ?)", [e.rawValue, qid])
        studyVersion += 1
    }

    func dueQuestionIDs() -> Set<String> {
        Set(DB.shared.query("SELECT qid FROM qreview WHERE due <= ?", [Date().timeIntervalSince1970]).compactMap { $0["qid"] as? String })
    }

    /// Deneme sınavı: dersler ağırlık tablosundaki payla orantılı, önce hiç çözülmemişler; sonra karışık sıra
    func mockExam(count: Int) -> [PQ] {
        let pool = practicePool()
        let tried = lastAttempts()
        let by = Dictionary(grouping: pool, by: { $0.noteID ?? "" })
        let total = Double(max(1, pool.count))
        var picked: [PQ] = []
        var rest: [PQ] = []
        for (_, qs) in by {
            let quota = Int((Double(qs.count) / total * Double(count)).rounded())
            let sorted = qs.shuffled().sorted { (tried[$0.id] == nil ? 0 : 1) < (tried[$1.id] == nil ? 0 : 1) }
            picked += sorted.prefix(quota)
            rest += sorted.dropFirst(quota)
        }
        if picked.count < count { picked += rest.shuffled().prefix(count - picked.count) }
        return Array(picked.shuffled().prefix(count))
    }
}

/// Çalış sekmesi: plan + soru çalışması (alt sekmeler üst çubukta)
struct CalisView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        switch CalisTab(rawValue: state.calisTab) ?? .today {
        case .today: TodayView()
        case .plan: PlanEditor()
        case .weight: WeightTable()
        case .solve: SelfSolve(mode: "pratik")
        case .review: SelfSolve(mode: "tekrar").id("tekrar")
        case .mock: MockExamView()
        case .stats: StatsView()
        }
    }
}

// MARK: 11–13 Önce kendin çöz / tekrar kutusu

struct SelfSolve: View {
    @EnvironmentObject var state: AppState
    let mode: String              // pratik | tekrar
    @AppStorage("practiceTimer") private var timer = false
    @AppStorage("practiceOrder") private var order = 0   // 0 çözmediklerim önce, 1 yeni yıllar önce, 2 karışık
    @State private var queue: [PQ] = []
    @State private var i = 0
    @State private var choice: String?
    @State private var revealed = false
    @State private var selfMark: Bool?
    @State private var start = Date()
    @State private var now = Date()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        let lessons = state.lessonWeights().filter { $0.count > 0 }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if mode == "pratik" {
                    Picker("Ders", selection: $state.practiceNote) {
                        Text("Tüm modül").tag(String?.none)
                        ForEach(lessons) { Text("\($0.lesson) (\($0.count))").tag(Optional($0.id)) }
                    }.frame(maxWidth: 420)
                    Picker("Sıra", selection: $order) { Text("Çözmediklerim önce").tag(0); Text("Yeni yıllar önce").tag(1); Text("Karışık").tag(2) }
                        .frame(width: 240)
                } else {
                    Text("Tekrar zamanı gelen sorular: yanlışlar ertesi gün, doğrular 2→4→8→16→30 gün sonra tekrar gelir.").font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Süre", isOn: $timer).toggleStyle(.checkbox)
                Spacer()
                if !queue.isEmpty { Text("\(min(i + 1, queue.count))/\(queue.count)").font(.callout.monospacedDigit()) }
            }
            Divider()
            if queue.isEmpty {
                Text(mode == "tekrar" ? "Şu an tekrar bekleyen soru yok." : "Soru yok. Modülü indeksle ya da başka ders seç.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if i >= queue.count {
                VStack(spacing: 8) {
                    Text("Bitti 🎉").font(.title2)
                    Button("Baştan") { load() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let q = queue[i]
                let wrong = revealed && ((q.key != nil && choice != q.key) || selfMark == false)
                HStack(alignment: .top, spacing: 0) {
                    QuestionCard(q: q, choice: $choice, revealed: $revealed, selfMark: $selfMark,
                                 elapsed: timer ? now.timeIntervalSince(start) : nil,
                                 onReveal: reveal, onNext: next)
                    if wrong, let n = q.noteID {
                        Divider().padding(.horizontal, 10)
                        LessonCardView(noteID: n, lesson: q.lesson, compact: true).id(n)
                            .frame(minWidth: 380, idealWidth: 460, maxWidth: 520)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.2), value: wrong)
            }
        }
        .padding(14)
        .onAppear(perform: load)
        .onChange(of: state.practiceNote) { _, _ in load() }
        .onChange(of: order) { _, _ in load() }
        .onReceive(tick) { if timer && !revealed { now = $0 } }
    }

    func load() {
        var pool = state.practicePool(note: mode == "pratik" ? state.practiceNote : nil)
        if mode == "tekrar" {
            let due = state.dueQuestionIDs()
            pool = pool.filter { due.contains($0.id) }
        } else {
            let tried = state.lastAttempts()
            switch order {
            case 0: pool = pool.filter { tried[$0.id] == nil } + pool.filter { tried[$0.id] != nil }
            case 2: pool.shuffle()
            default: break
            }
        }
        queue = pool; i = 0; resetQ()
    }

    func resetQ() { choice = nil; revealed = false; selfMark = nil; start = Date(); now = start }

    func reveal() {
        guard i < queue.count else { return }
        revealed = true
        let q = queue[i]
        if let k = q.key { state.recordAttempt(q, choice: choice, correct: choice == k, seconds: Date().timeIntervalSince(start), error: nil, mode: mode) }
    }

    func next() {
        let q = queue[i]
        if q.key == nil { state.recordAttempt(q, choice: choice, correct: selfMark, seconds: Date().timeIntervalSince(start), error: nil, mode: mode) }
        i += 1; resetQ()
    }
}

struct QuestionCard: View {
    @EnvironmentObject var state: AppState
    let q: PQ
    @Binding var choice: String?
    @Binding var revealed: Bool
    @Binding var selfMark: Bool?
    let elapsed: Double?
    let onReveal: () -> Void
    let onNext: () -> Void
    @State private var err: ErrorType?
    @State private var hoverOpt: String?
    @State private var struck = Set<String>()   // elenen şıklar (üstü çizili)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(q.year) · \(q.examName) · soru \(q.qIndex + 1)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if let e = elapsed { Text(String(format: "%d:%02d", Int(e) / 60, Int(e) % 60)).font(.callout.monospacedDigit()) }
                    Button("PDF'te gör") { state.openRelated(q.related) }.controlSize(.small).help("Soruyu çözüm sekmesinde (şekil/tablo varsa) açar")
                }
                if revealed { Text(q.lesson).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                Text(q.stem).font(.title3).textSelection(.enabled)
                if q.options.isEmpty { Text("Şıklar ayrıştırılamadı: PDF'te gör.").foregroundStyle(.orange) }
                ForEach(q.options, id: \.0) { o in optionRow(o) }
                Divider()
                if !revealed {
                    HStack {
                        Button("Cevabı göster") { withAnimation(Theme.snappy) { onReveal(); err = nil } }.glassButton(prominent: true).controlSize(.large).keyboardShortcut(.return, modifiers: [])
                        Text("Şıkka tıkla ya da A–E · ele: sağ tık ya da ⌥A–E").font(.caption).foregroundStyle(.secondary)
                    }
                } else { revealPanel }
            }
            .padding(.vertical, 4)
        }
        .background(keyHandlers)
        .onChange(of: q.id) { _, _ in struck = [] }
    }

    var keyHandlers: some View {
        HStack {
            ForEach(["a", "b", "c", "d", "e"], id: \.self) { k in
                Button("") { if !revealed { choice = k.uppercased() } }.keyboardShortcut(KeyEquivalent(Character(k)), modifiers: [])
                // ⌥A–E: şıkkı ele / geri al
                Button("") { toggleStrike(k.uppercased()) }.keyboardShortcut(KeyEquivalent(Character(k)), modifiers: .option)
            }
        }.opacity(0).frame(width: 0, height: 0)
    }

    func toggleStrike(_ l: String) {
        guard !revealed else { return }
        if struck.contains(l) { struck.remove(l) } else { struck.insert(l); if choice == l { choice = nil } }
    }

    func optionRow(_ o: (String, String)) -> some View {
        let isKey = revealed && q.key == o.0
        let isWrong = revealed && choice == o.0 && q.key != nil && q.key != o.0
        let out = struck.contains(o.0) && !isKey
        let picked = choice == o.0
        return Button { if !revealed { withAnimation(Theme.snappy) { choice = o.0; struck.remove(o.0) } } } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(o.0).font(.callout.weight(.bold)).frame(width: 26, height: 26)
                    .foregroundStyle(isKey || isWrong || picked ? Color.white : .primary)
                    .background(isKey ? Color.green : isWrong ? Color.red : picked ? Color.accentColor : Color.primary.opacity(0.08), in: Circle())
                Text(o.1).font(.body).multilineTextAlignment(.leading)
                    .strikethrough(out).foregroundStyle(out ? .secondary : .primary)
                Spacer()
                if isKey { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                if isWrong { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(isKey ? Color.green.opacity(0.12) : isWrong ? Color.red.opacity(0.1) : picked ? Color.accentColor.opacity(0.1)
                        : hoverOpt == o.0 && !revealed ? Color.primary.opacity(0.05) : .clear,
                        in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .contentShape(Rectangle())
            .animation(Theme.snappy, value: revealed)
        }.buttonStyle(.plain)
        .onHover { hoverOpt = $0 ? o.0 : (hoverOpt == o.0 ? nil : hoverOpt) }
        .contextMenu { Button(struck.contains(o.0) ? "Elemeyi geri al" : "Şıkkı ele (⌥\(o.0))") { toggleStrike(o.0) } }
    }

    @ViewBuilder var revealPanel: some View {
        if let k = q.key {
            let ok = choice == k
            HStack {
                Text(choice == nil ? "Boş bıraktın · doğru: \(k)" : ok ? "Doğru ✓" : "Yanlış · doğru: \(k)")
                    .font(.headline).foregroundStyle(ok ? .green : .red)
                Text("(\(q.keySource))").font(.caption).foregroundStyle(.secondary)
            }
            if !ok {
                HStack {
                    Text("Neden?").font(.callout)
                    ForEach(ErrorType.allCases, id: \.self) { e in
                        Button(e.title) { err = e; state.setErrorType(q.id, e) }
                            .buttonStyle(.bordered).tint(err == e ? .accentColor : .gray)
                    }
                }
            }
        } else {
            HStack {
                Text("Cevap anahtarı yok.").font(.callout).foregroundStyle(.secondary)
                Button("Çözümü aç") { state.openRelated(q.related) }
                Text("Kendin işaretle:").font(.callout)
                Button("Doğruydum") { selfMark = true }.tint(selfMark == true ? .green : .gray).buttonStyle(.bordered)
                Button("Yanlıştım") { selfMark = false }.tint(selfMark == false ? .red : .gray).buttonStyle(.bordered)
            }
        }
        HStack {
            Button("Sonraki") { onNext() }.glassButton(prominent: true).keyboardShortcut(.return, modifiers: [])
            if let n = q.noteID {
                Button("Ders kartı") { state.openLearn(n, tab: .card) }
                Button("Isı haritası") { state.openHeatmap(noteID: n) }
            }
        }
    }
}

// MARK: 27 Deneme sınavı

struct MockExamView: View {
    @EnvironmentObject var state: AppState
    @AppStorage("mockCount") private var count = 50
    @State private var exam: [PQ] = []
    @State private var answers: [String: String] = [:]
    @State private var i = 0
    @State private var start = Date()
    @State private var now = Date()
    @State private var finished = false
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var limit: Double { Double(exam.count) * 72 }   // soru başına 1,2 dk

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if exam.isEmpty { setup }
            else if finished { results }
            else { running }
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(tick) { t in
            guard !exam.isEmpty, !finished else { return }
            now = t
            if now.timeIntervalSince(start) >= limit { finish() }
        }
    }

    var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Deneme").font(.largeTitle.weight(.bold)).foregroundStyle(.purple)
            Text("Sorular derslerin çıkmışlardaki payıyla orantılı seçilir; önce hiç çözmediklerin. Süre soru başına 1,2 dk. Puan yalnızca cevabı bilinen sorulardan hesaplanır.")
                .foregroundStyle(.secondary)
            Stepper("Soru sayısı: \(count)", value: $count, in: 10...150, step: 10).frame(width: 220)
            Button("Başlat") {
                exam = state.mockExam(count: count); answers = [:]; i = 0; start = Date(); now = start; finished = false
            }.buttonStyle(.borderedProminent)
        }
    }

    var running: some View {
        let q = exam[i]
        let left = max(0, limit - now.timeIntervalSince(start))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Soru \(i + 1)/\(exam.count)").font(.headline)
                Text("\(answers.count) cevaplandı").foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%d:%02d", Int(left) / 60, Int(left) % 60)).font(.title3.monospacedDigit()).foregroundStyle(left < 300 ? .red : .primary)
                Button("Bitir") { finish() }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(exam.indices, id: \.self) { k in
                        Button("\(k + 1)") { i = k }.buttonStyle(.plain).font(.caption2.monospacedDigit()).frame(width: 24, height: 20)
                            .background(k == i ? Color.accentColor.opacity(0.4) : answers[exam[k].id] != nil ? Color.green.opacity(0.25) : Color.secondary.opacity(0.1),
                                        in: RoundedRectangle(cornerRadius: 3))
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(q.stem).font(.title3)
                    ForEach(q.options, id: \.0) { o in
                        Button { answers[q.id] = o.0 } label: {
                            HStack(alignment: .top) {
                                Text(o.0).font(.callout.weight(.bold)).frame(width: 22, height: 22)
                                    .background(answers[q.id] == o.0 ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.12), in: Circle())
                                Text(o.1)
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if q.options.isEmpty { Button("Şıklar ayrıştırılamadı: PDF'te gör") { state.openRelated(q.related) } }
                }
            }
            HStack {
                Button("Önceki") { i = max(0, i - 1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("Sonraki") { i = min(exam.count - 1, i + 1) }.keyboardShortcut(.rightArrow, modifiers: [])
            }
        }
    }

    struct LessonResult: Identifiable { let id: String; let ok: Int; let n: Int; var rate: Double { Double(ok) / Double(max(1, n)) } }

    func lessonResults(_ known: [PQ]) -> [LessonResult] {
        var d: [String: (Int, Int)] = [:]
        for q in known {
            let ok = answers[q.id] == q.key ? 1 : 0
            let c = d[q.lesson] ?? (0, 0)
            d[q.lesson] = (c.0 + ok, c.1 + 1)
        }
        return d.map { LessonResult(id: $0.key, ok: $0.value.0, n: $0.value.1) }.sorted { $0.rate < $1.rate }
    }

    func finish() {
        guard !finished else { return }
        finished = true
        let per = now.timeIntervalSince(start) / Double(max(1, exam.count))
        for q in exam {
            let c = answers[q.id]
            state.recordAttempt(q, choice: c, correct: q.key.map { c == $0 }, seconds: per, error: nil, mode: "deneme")
        }
    }

    var results: some View {
        let known = exam.filter { $0.key != nil }
        let right = known.filter { answers[$0.id] == $0.key }.count
        let byLesson = lessonResults(known)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sonuç: \(right)/\(known.count)").font(.title2.weight(.bold))
                if !known.isEmpty { Text("%\(right * 100 / known.count)").font(.title2).foregroundStyle(.secondary) }
                Spacer()
                Button("Yeni deneme") { exam = [] }
            }
            if known.count < exam.count { Text("\(exam.count - known.count) sorunun cevabı bilinmiyor (anahtar/çözüm yok): puana katılmadı.").font(.caption).foregroundStyle(.secondary) }
            Text("Ders bazında (en zayıf önce)").font(.headline)
            List {
                ForEach(byLesson) { l in
                    HStack { Text(l.id).lineLimit(1); Spacer(); Text("\(l.ok)/\(l.n)").monospacedDigit() }
                }
                Section("Yanlış / boş sorular") {
                    ForEach(known.filter { answers[$0.id] != $0.key }) { q in
                        Button { state.openRelated(q.related) } label: {
                            HStack { Text(q.stem).lineLimit(1); Spacer(); Text("\(answers[q.id] ?? "—") → \(q.key ?? "")").monospacedDigit() }
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

// MARK: 14 İstatistik

struct StatsView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let _ = state.studyVersion
        let rows = DB.shared.query("""
            SELECT m.note_id AS id, MAX(m.lesson) AS lesson, COUNT(*) AS n, SUM(a.correct) AS ok, SUM(a.correct IS NOT NULL) AS graded,
                   SUM(a.error_type = 'bilmiyordum') AS e1, SUM(a.error_type = 'iki_sik') AS e2, SUM(a.error_type = 'dikkatsizlik') AS e3
            FROM attempts a JOIN questions q ON q.id = a.qid JOIN mappings m ON m.qid = a.qid
            WHERE q.donem = ? AND q.modul = ? GROUP BY m.note_id
            """, [state.donem, state.modul])
        let total = rows.reduce(0) { $0 + ($1["n"] as? Int ?? 0) }
        let ok = rows.reduce(0) { $0 + ($1["ok"] as? Int ?? 0) }, graded = rows.reduce(0) { $0 + ($1["graded"] as? Int ?? 0) }
        let weak = rows.filter { ($0["graded"] as? Int ?? 0) >= 3 }
            .sorted { rate($0) < rate($1) }
        let days = DB.shared.query("""
            SELECT date(a.date, 'unixepoch', 'localtime') AS d, COUNT(*) AS n, SUM(a.correct) AS ok FROM attempts a JOIN questions q ON q.id = a.qid
            WHERE q.donem = ? AND q.modul = ? AND a.date > ? GROUP BY d ORDER BY d
            """, [state.donem, state.modul, Date().timeIntervalSince1970 - 14 * 86400])
        let maxD = max(1, days.map { $0["n"] as? Int ?? 0 }.max() ?? 1)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("İstatistik").font(.largeTitle.weight(.bold))
                TimeStats()
                LessonProgressView()
                ExamProgressView()
                Text("Sorular").font(.title2.weight(.semibold)).padding(.top, 6)
                HStack(spacing: 24) {
                    stat("\(total)", "çözülen")
                    stat(graded > 0 ? "%\(ok * 100 / graded)" : "—", "başarı")
                    stat("\(state.dueQuestionIDs().count)", "tekrar bekleyen")
                }
                if total == 0 { Text("Henüz deneme yok. \"Önce kendin çöz\" ya da \"Deneme sınavı\" ile başla.").foregroundStyle(.secondary) }
                if !days.isEmpty {
                    Text("Son 14 gün").font(.headline)
                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(Array(days.enumerated()), id: \.offset) { _, d in
                            let n = d["n"] as? Int ?? 0
                            VStack(spacing: 2) {
                                RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.6)).frame(width: 22, height: max(2, 80 * Double(n) / Double(maxD)))
                                Text(String((d["d"] as? String ?? "").suffix(2))).font(.caption2)
                            }.help("\(n) soru, \(d["ok"] as? Int ?? 0) doğru")
                        }
                    }
                }
                if !weak.isEmpty {
                    Text("En zayıf dersler (en az 3 cevabı bilinen deneme)").font(.headline)
                    ForEach(Array(weak.prefix(8).enumerated()), id: \.offset) { _, r in row(r) }
                }
                if !rows.isEmpty {
                    Text("Tüm dersler").font(.headline)
                    ForEach(Array(rows.sorted { ($0["n"] as? Int ?? 0) > ($1["n"] as? Int ?? 0) }.enumerated()), id: \.offset) { _, r in row(r) }
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 18).frame(maxWidth: 860, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func rate(_ r: [String: Any]) -> Double { Double(r["ok"] as? Int ?? 0) / Double(max(1, r["graded"] as? Int ?? 0)) }

    func stat(_ v: String, _ l: String) -> some View {
        VStack(alignment: .leading) { Text(v).font(.title.weight(.bold)); Text(l).font(.caption).foregroundStyle(.secondary) }
    }

    func row(_ r: [String: Any]) -> some View {
        let g = r["graded"] as? Int ?? 0
        let e = [("bilmiyordum", r["e1"] as? Int ?? 0), ("iki şık", r["e2"] as? Int ?? 0), ("dikkatsizlik", r["e3"] as? Int ?? 0)].filter { $0.1 > 0 }
        return HStack {
            Text(r["lesson"] as? String ?? "").lineLimit(1)
            Spacer()
            if !e.isEmpty { Text(e.map { "\($0.0) \($0.1)" }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
            Text(g > 0 ? "%\(Int(rate(r) * 100))" : "—").monospacedDigit().foregroundStyle(g == 0 ? Color.secondary : rate(r) >= 0.7 ? Color.green : rate(r) >= 0.5 ? Color.orange : Color.red)
            Text("\(r["n"] as? Int ?? 0) soru").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
        }
    }
}
