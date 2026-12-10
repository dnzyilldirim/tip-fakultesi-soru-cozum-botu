import SwiftUI

// MARK: - Veri: ağırlık tablosu (17) ve çalışma planı (25–26). Model kullanılmaz, yalnızca indeks.

struct LessonWeight: Identifiable {
    let id: String          // note_id
    let lesson: String
    let branch: String
    let count: Int          // benzersiz soru (aynı soru farklı yıllarda bir kez)
    let perYear: Double     // modülün sınav yıllarına göre yıllık ortalama
    let share: Double       // modüldeki payı (0–1)
    let years: [String]
    let recent: Int         // son 2 sınav yılındaki benzersiz soru
    let chunks: Int         // not uzunluğu (parça)
    let noteYear: Int?      // 2030 = bu yılın notu var; 2029 = henüz eski not
    var trend: String {
        guard count >= 3 else { return "" }
        let expected = Double(count) * 2 / Double(max(2, years.count))
        return Double(recent) > expected * 1.3 ? "↑" : Double(recent) < expected * 0.6 ? "↓" : ""
    }
}

struct PlanItem: Identifiable {
    let id: Int
    let day: String
    let kind: String        // oku | coz | tekrar | genel | deneme
    let ref: String         // note_id (genel/deneme için boş)
    let title: String
    let minutes: Int
    var done: Bool
}

extension AppState {
    static let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
    static func day(_ d: Date) -> String { dayFmt.string(from: d) }

    /// Modülün sınav yılları (yıl adı 4 haneli olanlar)
    func moduleYears() -> [String] {
        DB.shared.query("SELECT DISTINCT exam_year AS y FROM questions WHERE donem = ? AND modul = ? AND exam_year GLOB '20[0-9][0-9]' ORDER BY 1",
                        [donem, modul]).compactMap { $0["y"] as? String }
    }

    /// Ders başına ağırlık. Soru çıkmamış dersler de listede (0 soru), not uzunluğuyla.
    func lessonWeights() -> [LessonWeight] {
        let years = moduleYears()
        let rlist = years.suffix(2).isEmpty ? "''" : years.suffix(2).map { "'\($0)'" }.joined(separator: ",")
        let rows = DB.shared.query("""
            SELECT m.note_id AS id, COUNT(DISTINCT q.text_hash) AS n, GROUP_CONCAT(DISTINCT q.exam_year) AS yrs,
                   COUNT(DISTINCT CASE WHEN q.exam_year IN (\(rlist)) THEN q.text_hash END) AS r
            FROM mappings m JOIN questions q ON q.id = m.qid
            WHERE q.donem = ? AND q.modul = ? AND m.note_id IS NOT NULL AND m.method NOT IN ('disi', 'yok')
            GROUP BY m.note_id
            """, [donem, modul])
        var by: [String: [String: Any]] = [:]
        for r in rows { if let id = r["id"] as? String { by[id] = r } }
        let notes = DB.shared.query("SELECT note_id AS id, MAX(lesson) AS lesson, COUNT(*) AS c FROM chunks WHERE donem = ? AND modul = ? GROUP BY note_id",
                                    [donem, modul])
        let total = Double(max(1, by.values.reduce(0) { $0 + ($1["n"] as? Int ?? 0) }))
        let ny = Double(max(1, years.count))
        return notes.map { r in
            let id = r["id"] as? String ?? "", c = by[id]
            let n = c?["n"] as? Int ?? 0
            let lesson = r["lesson"] as? String ?? ""
            return LessonWeight(id: id, lesson: lesson, branch: Self.branch(of: lesson), count: n, perYear: Double(n) / ny,
                                share: Double(n) / total,
                                years: (c?["yrs"] as? String ?? "").split(separator: ",").map(String.init).sorted(),
                                recent: c?["r"] as? Int ?? 0, chunks: r["c"] as? Int ?? 0, noteYear: noteYear(id))
        }.sorted { ($0.count, $1.lesson) > ($1.count, $0.lesson) }
    }

    /// "Farmakoloji s2) Klinik…" → "Farmakoloji"
    static func branch(of lesson: String) -> String {
        if let r = lesson.range(of: #"\s+s\d"#, options: .regularExpression) { return String(lesson[..<r.lowerBound]) }
        return String(lesson.split(separator: " ").first ?? "")
    }

    // MARK: Plan

    var planKey: String { "d\(donem)_m\(modul)" }

    func planItems(from: String? = nil, to: String? = nil) -> [PlanItem] {
        var sql = "SELECT id, day, kind, ref, title, minutes, done FROM plan WHERE donem = ? AND modul = ?"
        var args: [Any?] = [donem, modul]
        if let f = from { sql += " AND day >= ?"; args.append(f) }
        if let t = to { sql += " AND day <= ?"; args.append(t) }
        return DB.shared.query(sql + " ORDER BY day, id", args).map {
            PlanItem(id: $0["id"] as? Int ?? 0, day: $0["day"] as? String ?? "", kind: $0["kind"] as? String ?? "",
                     ref: $0["ref"] as? String ?? "", title: $0["title"] as? String ?? "", minutes: $0["minutes"] as? Int ?? 0,
                     done: ($0["done"] as? Int ?? 0) != 0)
        }
    }

    func setDone(_ id: Int, _ done: Bool) {
        DB.shared.exec("UPDATE plan SET done = ? WHERE id = ?", [done ? 1 : 0, id])
        studyVersion += 1
    }

    /// Plan üretimi. Ağırlıklı ders sırası: çok soru çıkan önce. Her ders: oku → çöz (aynı/sonraki gün) → tekrar (+1, +4 gün).
    /// Süre yetmezse az soru çıkan derslerin okuma süresi kısaltılır ("hızlı oku"). Son gün genel tekrar + deneme.
    /// Biten (işaretlenmiş) maddeler korunur; okunmuş dersler yeniden planlanmaz.
    func buildPlan(examDate: Date, dailyMinutes: Int) -> String {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let examDay = cal.startOfDay(for: examDate)
        let days = cal.dateComponents([.day], from: today, to: examDay).day ?? 0
        guard days >= 1 else { return "Sınav tarihi bugünden sonra olmalı." }
        let todayS = Self.day(today)
        let doneReads = Set(DB.shared.query("SELECT ref FROM plan WHERE donem = ? AND modul = ? AND kind = 'oku' AND done = 1", [donem, modul])
            .compactMap { $0["ref"] as? String })
        DB.shared.exec("DELETE FROM plan WHERE donem = ? AND modul = ? AND done = 0", [donem, modul])

        // Zayıf dersler öne (soru çalışmasındaki yanlış oranı ağırlığı en çok %50 artırır)
        var wrong: [String: Double] = [:]
        for r in DB.shared.query("""
            SELECT m.note_id AS id, AVG(1.0 - a.correct) AS w FROM attempts a JOIN mappings m ON m.qid = a.qid
            WHERE a.correct IS NOT NULL GROUP BY m.note_id HAVING COUNT(*) >= 3
            """) { if let id = r["id"] as? String { wrong[id] = r["w"] as? Double ?? 0 } }
        let lessons = lessonWeights().filter { !doneReads.contains($0.id) }
            .sorted { Double($0.count) * (1 + 0.5 * (wrong[$0.id] ?? 0)) > Double($1.count) * (1 + 0.5 * (wrong[$1.id] ?? 0)) }
        guard !lessons.isEmpty else { studyVersion += 1; return "Planlanacak ders yok (indeks boş ya da hepsi okundu)." }
        func readMin(_ l: LessonWeight) -> Int { min(120, max(15, l.chunks * 5)) }
        func solveMin(_ l: LessonWeight) -> Int { l.count == 0 ? 0 : max(10, Int(Double(l.count) * 1.5)) }
        // Son gün (en az 4 gün varsa) genel tekrar ve deneme
        let studyDays = days >= 4 ? days - 1 : days
        let capacity = studyDays * dailyMinutes
        let need = lessons.reduce(0) { $0 + readMin($1) + solveMin($1) + 2 * max(10, readMin($1) / 4) }
        // Sığmıyorsa: payı küçük derslerden başlayarak okumayı kısalt
        var quick = Set<String>()
        if need > capacity {
            var over = need - capacity
            for l in lessons.sorted(by: { $0.share < $1.share }) where over > 0 {
                quick.insert(l.id); over -= Int(Double(readMin(l)) * 0.6)
            }
        }
        struct PTask { var day: Int; let kind: String; let ref: String; let title: String; let minutes: Int }
        var tasks: [PTask] = []
        var load = Array(repeating: 0, count: max(1, studyDays))
        func place(_ kind: String, _ l: LessonWeight, _ m: Int, earliest: Int) -> Int {
            var d = min(earliest, studyDays - 1)
            while d < studyDays - 1 && load[d] + m > Int(Double(dailyMinutes) * 1.1) { d += 1 }
            load[d] += m
            let title: String
            switch kind {
            case "oku": title = (quick.contains(l.id) ? "Hızlı oku: " : "Oku: ") + l.lesson
            case "coz": title = "Çöz: \(l.lesson) (\(l.count) soru)"
            default: title = "Tekrar: " + l.lesson
            }
            tasks.append(PTask(day: d, kind: kind, ref: l.id, title: title, minutes: m))
            return d
        }
        var cursor = 0
        for l in lessons {
            let r = quick.contains(l.id) ? max(10, readMin(l) * 2 / 5) : readMin(l)
            let d = place("oku", l, r, earliest: cursor)
            cursor = d
            var last = d
            if solveMin(l) > 0 { last = place("coz", l, solveMin(l), earliest: d) }
            let rv = max(10, r / 4)
            if last + 1 < studyDays { _ = place("tekrar", l, rv, earliest: last + 1) }
            if last + 4 < studyDays { _ = place("tekrar", l, rv, earliest: last + 4) }
        }
        if days >= 4 {
            tasks.append(PTask(day: days - 1, kind: "genel", ref: "", title: "Genel tekrar: ısı haritasında en sıcak paragraflar", minutes: dailyMinutes / 2))
            tasks.append(PTask(day: days - 1, kind: "deneme", ref: "", title: "Deneme sınavı (ağırlıklı, süreli)", minutes: dailyMinutes / 2))
        }
        for t in tasks.sorted(by: { ($0.day, $0.kind == "tekrar" ? 0 : 1) < ($1.day, $1.kind == "tekrar" ? 0 : 1) }) {
            let ds = Self.day(cal.date(byAdding: .day, value: t.day, to: today)!)
            DB.shared.exec("INSERT INTO plan (day, kind, ref, title, minutes, done, donem, modul) VALUES (?,?,?,?,?,0,?,?)",
                           [ds, t.kind, t.ref, t.title, t.minutes, donem, modul])
        }
        studyVersion += 1
        let overflow = load.enumerated().filter { $0.element > dailyMinutes * 11 / 10 }.count
        var msg = "\(tasks.count) madde, \(studyDays) güne dağıtıldı (bugün: \(todayS))."
        if !quick.isEmpty { msg += " Süre yetmediği için az soru çıkan \(quick.count) ders hızlı okumaya alındı." }
        if overflow > 0 { msg += " \(overflow) gün günlük süreyi aşıyor." }
        return msg
    }

    /// Plan maddesine tıklayınca ilgili sekme
    func openPlanItem(_ it: PlanItem) {
        switch it.kind {
        case "oku": learnNote = it.ref; learnTab = 0; section = .ders
        case "tekrar": learnNote = it.ref; learnTab = 1; section = .ders
        case "coz": practiceNote = it.ref; section = .calisma
        case "deneme": practiceNote = nil; section = .calisma
        default: heatNote = nil; section = .harita
        }
    }

    /// Bugün yapılmamış madde var mı (açılışta Bugün ekranı için)
    func hasTodayPlan() -> Bool {
        let t = Self.day(Date())
        return !(DB.shared.query("SELECT 1 FROM plan WHERE donem = ? AND modul = ? AND day <= ? AND done = 0 LIMIT 1", [donem, modul, t]).isEmpty)
    }
}

// MARK: - Görünüm

struct PlanView: View {
    @EnvironmentObject var state: AppState
    @AppStorage("planTab") private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Bugün").tag(0)
                Text("Plan").tag(1)
                Text("Ağırlık tablosu").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 360).padding(8)
            Divider()
            switch tab {
            case 0: TodayView()
            case 1: PlanEditor()
            default: WeightTable()
            }
        }
    }
}

private func kindIcon(_ k: String) -> String {
    switch k {
    case "oku": return "book"
    case "coz": return "checklist"
    case "tekrar": return "arrow.clockwise"
    case "deneme": return "timer"
    default: return "flame"
    }
}

struct PlanRow: View {
    @EnvironmentObject var state: AppState
    let item: PlanItem
    var body: some View {
        HStack(spacing: 8) {
            Button { state.setDone(item.id, !item.done) } label: {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle").foregroundStyle(item.done ? .green : .secondary)
            }.buttonStyle(.plain)
            Image(systemName: kindIcon(item.kind)).frame(width: 18).foregroundStyle(.secondary)
            Text(item.title).strikethrough(item.done).foregroundStyle(item.done ? .secondary : .primary).lineLimit(2)
            Spacer()
            Text("\(item.minutes) dk").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Button("Aç") { state.openPlanItem(item) }.controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}

struct TodayView: View {
    @EnvironmentObject var state: AppState
    @AppStorage("planTab") private var tab = 0

    var body: some View {
        let _ = state.studyVersion
        let today = AppState.day(Date())
        let items = state.planItems(to: today)
        let late = items.filter { $0.day < today && !$0.done }
        let now = items.filter { $0.day == today }
        let doneMin = now.filter(\.done).reduce(0) { $0 + $1.minutes }, allMin = now.reduce(0) { $0 + $1.minutes }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Bugün").font(.title2.weight(.semibold))
                    Text(Date().formatted(date: .complete, time: .omitted)).foregroundStyle(.secondary)
                    Spacer()
                    if allMin > 0 {
                        ProgressView(value: Double(doneMin), total: Double(allMin)).frame(width: 140)
                        Text("\(doneMin)/\(allMin) dk").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if items.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Henüz plan yok.").font(.headline)
                        Text("Plan sekmesinde sınav tarihini ve günlük süreni gir; dersler soru ağırlığına göre günlere dağıtılır.")
                            .foregroundStyle(.secondary)
                        Button("Plan oluştur") { tab = 1 }.buttonStyle(.borderedProminent)
                    }
                }
                DueStrip()
                if !late.isEmpty {
                    GroupBox(label: Label("Geciken (\(late.count))", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)) {
                        VStack(alignment: .leading) { ForEach(late) { PlanRow(item: $0) } }
                    }
                }
                if !now.isEmpty {
                    GroupBox(label: Text("Bugünün listesi")) {
                        VStack(alignment: .leading) { ForEach(now) { PlanRow(item: $0) } }
                    }
                } else if !items.isEmpty {
                    Text("Bugün için madde yok.").foregroundStyle(.secondary)
                }
                Text("Sıra: önce tekrarlar, sonra yeni ders. \"Aç\" ilgili sekmeyi açar: oku → ders kartı, tekrar → bilgi kartları, çöz → o dersin soruları.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16).frame(maxWidth: 820, alignment: .leading)
        }
    }
}

struct PlanEditor: View {
    @EnvironmentObject var state: AppState
    @AppStorage("dailyMinutes") private var dailyMinutes = 240
    @AppStorage("openToday") private var openToday = true
    @State private var examDate = Date().addingTimeInterval(14 * 86400)
    @State private var msg = ""

    var body: some View {
        let _ = state.studyVersion
        let items = state.planItems()
        let byDay = Dictionary(grouping: items, by: \.day)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                DatePicker("Sınav tarihi", selection: $examDate, displayedComponents: .date).frame(width: 230)
                Stepper("Günlük: \(dailyMinutes) dk", value: $dailyMinutes, in: 30...720, step: 30).frame(width: 180)
                Button(items.isEmpty ? "Plan oluştur" : "Yeniden oluştur") {
                    UserDefaults.standard.set(examDate.timeIntervalSince1970, forKey: "examDate_\(state.planKey)")
                    msg = state.buildPlan(examDate: examDate, dailyMinutes: dailyMinutes)
                }.buttonStyle(.borderedProminent)
                Toggle("Açılışta Bugün", isOn: $openToday).toggleStyle(.checkbox)
                Spacer()
            }
            .padding(12)
            if !msg.isEmpty { Text(msg).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 6) }
            Text("Nasıl hesaplanır: dersler ağırlık tablosundaki soru sayısına göre sıralanır (çok çıkan önce). Okuma süresi not uzunluğundan, çözme süresi soru başına 1,5 dk. Her ders okunduktan 1 ve 4 gün sonra tekrar. Soru çalışmasında yanlış oranı yüksek dersler öne alınır. Süre yetmezse az soru çıkan dersler hızlı okumaya alınır. Son gün genel tekrar + deneme. İşaretlediğin maddeler yeniden oluşturmada korunur.")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.bottom, 8)
            Divider()
            List {
                ForEach(byDay.keys.sorted(), id: \.self) { d in
                    Section(header: DayHeader(day: d, items: byDay[d] ?? [], examDay: AppState.day(examDate))) {
                        ForEach(byDay[d] ?? []) { PlanRow(item: $0) }
                    }
                }
            }
        }
        .onAppear {
            let t = UserDefaults.standard.double(forKey: "examDate_\(state.planKey)")
            if t > 0 { examDate = Date(timeIntervalSince1970: t) }
        }
    }
}

struct DayHeader: View {
    let day: String
    let items: [PlanItem]
    let examDay: String
    var body: some View {
        let m = items.reduce(0) { $0 + $1.minutes }
        let d = AppState.dayFmt.date(from: day) ?? Date()
        HStack {
            Text(d.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.headline)
            if day == AppState.day(Date()) { Text("bugün").font(.caption).padding(.horizontal, 6).background(.blue.opacity(0.2), in: Capsule()) }
            Spacer()
            Text("\(items.filter(\.done).count)/\(items.count) · \(m) dk").font(.caption.monospacedDigit())
        }
    }
}

struct WeightTable: View {
    @EnvironmentObject var state: AppState
    @State private var sort = [KeyPathComparator(\LessonWeight.count, order: .reverse)]

    var body: some View {
        let _ = state.indexVersion
        let rows = state.lessonWeights().sorted(using: sort)
        let years = state.moduleYears()
        let branches = Dictionary(grouping: rows, by: \.branch).map { ($0.key, $0.value.reduce(0) { $0 + $1.count }) }.sorted { $0.1 > $1.1 }
        let total = max(1, branches.reduce(0) { $0 + $1.1 })
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Hangi ders sınavda ne kadar yer tutuyor? Sınav yılları: \(years.joined(separator: ", ")) (\(years.count) yıl). Aynı soru farklı yıllarda çıktıysa bir kez sayılır. Final/Büt'teki başka modül soruları ve notta karşılığı olmayanlar sayılmaz.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(branches.prefix(8), id: \.0) { b in
                        Text("\(b.0) %\(Int((Double(b.1) / Double(total) * 100).rounded()))")
                            .font(.caption).padding(.horizontal, 7).padding(.vertical, 2)
                            .background(heat(Double(b.1) / Double(branches.first?.1 ?? 1)).opacity(0.35), in: Capsule())
                    }
                }
            }.padding(10)
            Divider()
            Table(rows, sortOrder: $sort) {
                TableColumn("Ders", value: \.lesson) { r in
                    Text(r.lesson).lineLimit(1).help(r.lesson)
                }.width(min: 220, ideal: 380)
                TableColumn("Soru", value: \.count) { r in
                    HStack(spacing: 4) {
                        Text("\(r.count)").monospacedDigit()
                        Text(r.trend).foregroundStyle(r.trend == "↑" ? .green : .orange).help("Son 2 yılda beklenenden çok (↑) / az (↓)")
                    }
                }.width(56)
                TableColumn("Yılda ort.", value: \.perYear) { r in Text(String(format: "%.1f", r.perYear)).monospacedDigit() }.width(64)
                TableColumn("Pay", value: \.share) { r in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(heat(min(1, r.share * 8))).frame(width: max(2, r.share * 300), height: 6)
                        Text("%\(String(format: "%.1f", r.share * 100))").font(.caption.monospacedDigit())
                    }
                }.width(min: 90, ideal: 120)
                TableColumn("Çıktığı yıllar") { r in Text(r.years.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
                TableColumn("Not", value: \.chunks) { r in
                    Text(r.noteYear.map { $0 >= 2030 ? "\($0) ✓" : "\($0) · eski" } ?? "—").font(.caption)
                        .foregroundStyle((r.noteYear ?? 2030) < 2030 ? .orange : .secondary)
                        .help("2030: bu yılın notu (ders işlendi). Eski: bu yıl henüz işlenmedi, geçen yılın notu kullanılıyor.")
                }.width(70)
            }
            .contextMenu(forSelectionType: LessonWeight.ID.self) { ids in
                if let id = ids.first {
                    Button("Ders kartını aç") { state.learnNote = id; state.learnTab = 0; state.section = .ders }
                    Button("Isı haritasında göster") { state.openHeatmap(noteID: id) }
                    Button("Sorularını çöz") { state.practiceNote = id; state.section = .calisma }
                }
            }
        }
    }
}

/// Bugün ekranında: tekrar zamanı gelen bilgi kartları ve sorular
struct DueStrip: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let _ = state.studyVersion
        let cards = state.cards(note: nil, dueOnly: true).count
        let qs = state.dueQuestionIDs().count
        if cards + qs > 0 {
            HStack(spacing: 12) {
                Image(systemName: "arrow.clockwise.circle").foregroundStyle(.blue)
                if cards > 0 {
                    Button("\(cards) bilgi kartı tekrar bekliyor") {
                        state.learnTab = 1; state.section = .ders
                    }.buttonStyle(.link)
                }
                if qs > 0 {
                    Button("\(qs) soru tekrar bekliyor") {
                        UserDefaults.standard.set(1, forKey: "practiceTab"); state.section = .calisma
                    }.buttonStyle(.link)
                }
                Spacer()
            }
            .padding(10).background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
