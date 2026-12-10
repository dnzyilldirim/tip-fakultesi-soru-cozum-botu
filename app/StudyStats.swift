import SwiftUI

// İstatistik: çalışma süresi · ders ilerlemesi · çıkmış (sınav) ilerlemesi

private func num(_ v: Any?) -> Double { (v as? Double) ?? Double(v as? Int ?? 0) }

// MARK: Süre

@MainActor struct TimeSummary {
    var perDay: [String: [String: Double]] = [:]
    var byKind: [String: Double] = [:]
    var lessons: [(name: String, kinds: [String: Double], total: Double)] = []
    var todayT = 0.0, weekT = 0.0, allT = 0.0, avg7 = 0.0
    var weekHit = 0, weekDays = 1, streak = 0, active7 = 0
    var best: String?
    func tot(_ d: String) -> Double { (perDay[d] ?? [:]).values.reduce(0, +) }

    static func dayS(_ o: Int) -> String {
        let cal = Calendar.current
        return AppState.day(cal.date(byAdding: .day, value: -o, to: cal.startOfDay(for: Date()))!)
    }

    static func load(donem: Int, modul: Int, goalS: Double, scope: Int) -> TimeSummary {
        var t = TimeSummary()
        for r in DB.shared.query("SELECT day, kind, SUM(secs) AS s FROM study_time GROUP BY day, kind") {
            t.perDay[r["day"] as? String ?? "", default: [:]][r["kind"] as? String ?? ""] = num(r["s"])
        }
        t.todayT = t.tot(dayS(0))
        let wd = (Calendar.current.component(.weekday, from: Date()) + 5) % 7   // Pazartesi = 0
        let week = (0...wd).map(dayS)
        t.weekDays = wd + 1
        t.weekHit = week.filter { t.tot($0) >= goalS }.count
        t.weekT = week.map(t.tot).reduce(0, +)
        var o = t.todayT >= goalS ? 0 : 1          // bugün daha bitmediyse seri dünden sayılır
        while t.tot(dayS(o)) >= goalS { t.streak += 1; o += 1 }
        let last7 = (0..<7).map { t.tot(dayS($0)) }
        t.avg7 = last7.reduce(0, +) / 7
        t.active7 = last7.filter { $0 >= 60 }.count
        t.allT = t.perDay.keys.map(t.tot).reduce(0, +)
        t.best = t.perDay.keys.max { t.tot($0) < t.tot($1) }
        let since = scope == 0 ? dayS(6) : scope == 1 ? dayS(29) : "0000"
        for (d, k) in t.perDay where d >= since { for (kk, v) in k { t.byKind[kk, default: 0] += v } }
        var by: [String: [String: Double]] = [:]
        for r in DB.shared.query("""
            SELECT lesson, kind, SUM(secs) AS s FROM study_time WHERE donem = ? AND modul = ? AND lesson != '' AND day >= ? GROUP BY lesson, kind
            """, [donem, modul, since]) {
            by[r["lesson"] as? String ?? "", default: [:]][r["kind"] as? String ?? ""] = num(r["s"])
        }
        t.lessons = by.map { ($0.key, $0.value, $0.value.values.reduce(0, +)) }.sorted { $0.total > $1.total }
        return t
    }
}

struct TimeStats: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var clock = StudyClock.shared
    @AppStorage("dailyMinutes") private var goal = 240
    @State private var scope = 0

    var body: some View {
        let _ = clock.todaySecs
        let goalS = Double(goal * 60)
        let t = TimeSummary.load(donem: state.donem, modul: state.modul, goalS: goalS, scope: scope)
        let kindT = max(1, t.byKind.values.reduce(0, +))
        let maxL = max(1, t.lessons.first?.total ?? 1)
        let days = (0..<14).reversed().map(TimeSummary.dayS)
        let maxD = max(goalS, days.map(t.tot).max() ?? 0) * 1.1
        let H: CGFloat = 110
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Çalışma süresi").font(.title2.weight(.semibold))
                Spacer()
                Stepper("Günlük hedef: \(goal) dk", value: $goal, in: 30...720, step: 30).controlSize(.small).fixedSize()
            }
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(StudyClock.fmt(t.todayT)).font(.title.weight(.bold))
                    ProgressView(value: min(1, t.todayT / goalS)).frame(width: 120).tint(t.todayT >= goalS ? .green : .accentColor)
                    Text(t.todayT >= goalS ? "bugün hedef tamam ✓" : "bugün · hedefe \(StudyClock.fmt(goalS - t.todayT))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                StatBig(v: "\(t.weekHit)/\(t.weekDays)", l: "bu hafta hedefe\nulaşılan gün")
                StatBig(v: StudyClock.fmt(t.weekT), l: "bu hafta\ntoplam")
                StatBig(v: "\(t.streak) gün", l: "hedef\nserisi")
                StatBig(v: StudyClock.fmt(t.avg7), l: "son 7 gün ort./gün\n(\(t.active7) gün çalışıldı)")
            }
            // Son 14 gün: türe göre yığılmış çubuk + hedef çizgisi
            ZStack(alignment: .bottomLeading) {
                Rectangle().fill(Color.green.opacity(0.6)).frame(height: 1).offset(y: -H * goalS / maxD - 16)
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(days, id: \.self) { d in
                        let k = t.perDay[d] ?? [:]
                        let hit = t.tot(d) >= goalS
                        VStack(spacing: 2) {
                            VStack(spacing: 0) {
                                ForEach(StudyClock.kinds.reversed(), id: \.0) { kind, _, c in
                                    Rectangle().fill(c.opacity(0.75)).frame(height: H * (k[kind] ?? 0) / maxD)
                                }
                            }
                            .frame(width: 24).clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            Text(hit ? "✓" : String(d.suffix(2))).font(.caption2.monospacedDigit())
                                .foregroundStyle(hit ? Color.green : .secondary).frame(height: 14)
                        }
                        .help("\(d): \(StudyClock.fmt(t.tot(d)))" + StudyClock.kinds.map { kind, title, _ in
                            (k[kind] ?? 0) >= 60 ? "\n\(title): \(StudyClock.fmt(k[kind] ?? 0))" : "" }.joined())
                    }
                }
            }
            .frame(height: H + 18, alignment: .bottom)
            HStack(spacing: 12) {
                ForEach(StudyClock.kinds, id: \.0) { _, title, c in
                    HStack(spacing: 4) { Circle().fill(c.opacity(0.75)).frame(width: 8, height: 8); Text(title).font(.caption) }
                }
                Text("— hedef").font(.caption).foregroundStyle(.green)
            }
            Picker("", selection: $scope) { Text("Son 7 gün").tag(0); Text("Son 30 gün").tag(1); Text("Tümü").tag(2) }
                .pickerStyle(.segmented).labelsHidden().frame(width: 280)
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(StudyClock.kinds, id: \.0) { kind, _, c in
                        Rectangle().fill(c.opacity(0.75)).frame(width: max(0, (g.size.width - 6) * (t.byKind[kind] ?? 0) / kindT))
                    }
                }
            }
            .frame(height: 12).clipShape(Capsule())
            HStack(spacing: 18) {
                ForEach(StudyClock.kinds.filter { (t.byKind[$0.0] ?? 0) >= 60 }, id: \.0) { kind, title, c in
                    let v = t.byKind[kind] ?? 0
                    VStack(alignment: .leading, spacing: 1) {
                        Text(StudyClock.fmt(v)).font(.headline.monospacedDigit()).foregroundStyle(c)
                        Text("\(title) · %\(Int(v * 100 / kindT))").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !t.lessons.isEmpty {
                Text("Derslere göre süre (Modül \(state.modul))").font(.headline)
                ForEach(Array(t.lessons.prefix(15).enumerated()), id: \.offset) { _, l in
                    HStack(spacing: 8) {
                        Text(AppState.shortLesson(l.name)).lineLimit(1).frame(width: 230, alignment: .leading).help(l.name)
                        HStack(spacing: 1) {
                            ForEach(StudyClock.kinds, id: \.0) { kind, _, c in
                                Rectangle().fill(c.opacity(0.75)).frame(width: 260 * (l.kinds[kind] ?? 0) / maxL)
                            }
                        }
                        .frame(height: 10).clipShape(RoundedRectangle(cornerRadius: 3))
                        Spacer()
                        Text(StudyClock.fmt(l.total)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Toplam \(StudyClock.fmt(t.allT))" + (t.best.map { " · en uzun gün \($0): \(StudyClock.fmt(t.tot($0)))" } ?? "")
                 + " · Sayaç uygulama öndeyken sayar, 3 dk hareketsizlikte durur.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14).cardSurface(Theme.radius)
        .onAppear { clock.flush() }
    }
}

struct StatBig: View {
    let v: String, l: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(v).font(.title2.weight(.bold).monospacedDigit())
            Text(l).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Ders ilerlemesi

/// Ders ilerlemesi (%): not okuma %30 · ders kartı %10 · bilgi kartları %20 · sorular %40.
/// Verisi olmayan bileşen (soru/kart yoksa) hesaba katılmaz, ağırlıklar yeniden ölçeklenir.
@MainActor struct LessonProgress: Identifiable {
    let id: String, lesson: String
    let read: Double, card: Double, flash: Double?, qs: Double?
    let readMin: Int, readTarget: Int, cardsDone: Int, cardsAll: Int, qDone: Int, qAll: Int
    var total: Double {
        let parts: [(Double?, Double)] = [(read, 0.3), (card, 0.1), (flash, 0.2), (qs, 0.4)]
        let w = parts.filter { $0.0 != nil }.reduce(0) { $0 + $1.1 }
        return parts.reduce(0) { $0 + ($1.0 ?? 0) * $1.1 } / max(0.0001, w)
    }

    static func load(_ state: AppState) -> [LessonProgress] {
        let d = state.donem, m = state.modul
        let ws = state.lessonWeights()
        guard !ws.isEmpty else { return [] }
        func map(_ sql: String, _ args: [Any?]) -> [String: [String: Any]] {
            var r: [String: [String: Any]] = [:]
            for x in DB.shared.query(sql, args) { if let id = x["id"] as? String { r[id] = x } }
            return r
        }
        let ids = ws.map { "'\($0.id.replacingOccurrences(of: "'", with: "''"))'" }.joined(separator: ",")
        let chars = map("SELECT note_id AS id, SUM(length(text)) AS c FROM chunks WHERE note_id IN (\(ids)) GROUP BY note_id", [])
        let time = map("""
            SELECT note_id AS id, SUM(CASE WHEN tab = \(LearnTab.note.rawValue) THEN secs ELSE 0 END) AS rd,
                   SUM(CASE WHEN tab = \(LearnTab.card.rawValue) THEN secs ELSE 0 END) AS cd
            FROM study_time WHERE note_id IN (\(ids)) GROUP BY note_id
            """, [])
        let cards = map("SELECT note_id AS id, COUNT(*) AS n, SUM(last IS NOT NULL OR box > 1) AS r FROM cards WHERE note_id IN (\(ids)) GROUP BY note_id", [])
        let qs = map("""
            SELECT note_id AS id, COUNT(DISTINCT uq) AS n,
                   COUNT(DISTINCT CASE WHEN qid IN (SELECT qid FROM attempts) OR qid IN (SELECT qid FROM solutions) THEN uq END) AS r
            FROM solid WHERE donem = ? AND modul = ? GROUP BY note_id
            """, [d, m])
        return ws.map { w in
            // Okuma hedefi: ~900 karakter/dk, en az 10 dk
            let target = max(10.0, num(chars[w.id]?["c"]) / 900)
            let rd = num(time[w.id]?["rd"]) / 60, cd = num(time[w.id]?["cd"]) / 60
            let cn = Int(num(cards[w.id]?["n"])), cr = Int(num(cards[w.id]?["r"]))
            let qn = Int(num(qs[w.id]?["n"])), qr = Int(num(qs[w.id]?["r"]))
            return LessonProgress(id: w.id, lesson: w.lesson, read: min(1, rd / target), card: min(1, cd / 3),
                                  flash: cn > 0 ? Double(cr) / Double(cn) : nil, qs: qn > 0 ? Double(qr) / Double(qn) : nil,
                                  readMin: Int(rd), readTarget: Int(target), cardsDone: cr, cardsAll: cn, qDone: qr, qAll: qn)
        }
    }
}

struct LessonProgressView: View {
    @EnvironmentObject var state: AppState
    @State private var showAll = false
    var body: some View {
        let _ = state.studyVersion
        let _ = StudyClock.shared.todaySecs
        let list = LessonProgress.load(state)
        let avg = list.isEmpty ? 0 : list.map(\.total).reduce(0, +) / Double(list.count)
        let done = list.filter { $0.total >= 0.8 }.count, started = list.filter { $0.total > 0.02 }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Ders ilerlemesi").font(.title2.weight(.semibold))
                Spacer()
                Text("Not %30 · ders kartı %10 · bilgi kartları %20 · sorular %40").font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("%\(Int(avg * 100))").font(.title.weight(.bold))
                    ProgressView(value: avg).frame(width: 120)
                    Text("Modül \(state.modul) ortalaması").font(.caption).foregroundStyle(.secondary)
                }
                StatBig(v: "\(done)/\(list.count)", l: "ders %80+\ntamam")
                StatBig(v: "\(started)", l: "başlanan\nders")
                StatBig(v: "\(list.count - started)", l: "hiç açılmamış\nders")
            }
            // Soru ağırlığına göre sıralı (lessonWeights sırası)
            ForEach(showAll ? list : Array(list.prefix(12))) { p in
                HStack(spacing: 8) {
                    Text(AppState.shortLesson(p.lesson)).lineLimit(1).frame(width: 230, alignment: .leading).help(p.lesson)
                    ProgressView(value: p.total).frame(width: 140).tint(p.total >= 0.8 ? .green : p.total >= 0.4 ? .accentColor : .orange)
                    Text("%\(Int(p.total * 100))").font(.callout.monospacedDigit().weight(.semibold)).frame(width: 44, alignment: .trailing)
                    Text(detail(p)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("Aç") { state.openLearn(p.id, tab: p.read < 1 ? .note : .card) }.controlSize(.small).buttonStyle(.borderless)
                }
            }
            if list.count > 12 { Button(showAll ? "Daha az" : "Tümü (\(list.count))") { showAll.toggle() }.buttonStyle(.borderless) }
        }
        .padding(14).cardSurface(Theme.radius)
    }

    func detail(_ p: LessonProgress) -> String {
        var a = ["not \(p.readMin)/\(p.readTarget) dk", p.card >= 1 ? "kart ✓" : "kart –"]
        if p.cardsAll > 0 { a.append("bilgi kartı \(p.cardsDone)/\(p.cardsAll)") }
        if p.qAll > 0 { a.append("soru \(p.qDone)/\(p.qAll)") }
        return a.joined(separator: " · ")
    }
}

// MARK: Çıkmış ilerlemesi

/// Sınav başına: kaç soru incelendi (Çözüm'de ≥10 sn), kaçında ders notu açıldı, kaçı 5 aşamalı çözüldü, kaçı kendin çözüldü (+ doğru %)
struct ExamProgressView: View {
    @EnvironmentObject var state: AppState
    @State private var showAll = false
    var body: some View {
        let _ = state.studyVersion
        let _ = StudyClock.shared.todaySecs
        let rows = DB.shared.query("""
            SELECT q.exam_id AS id, MAX(q.exam_name) AS name, MAX(q.exam_year) AS year, COUNT(*) AS n,
                   SUM(COALESCE(s.secs, 0) >= 10) AS seen, SUM(COALESCE(s.note_secs, 0) >= 5) AS noted,
                   SUM(q.id IN (SELECT qid FROM solutions)) AS solved,
                   SUM(q.id IN (SELECT qid FROM attempts)) AS tried,
                   SUM(q.id IN (SELECT qid FROM attempts WHERE correct = 1)) AS ok,
                   SUM(q.id IN (SELECT qid FROM attempts WHERE correct IS NOT NULL)) AS graded
            FROM questions q LEFT JOIN qseen s ON s.qid = q.id
            WHERE q.donem = ? AND q.modul = ? GROUP BY q.exam_id ORDER BY year DESC, name
            """, [state.donem, state.modul])
        let sum = { (k: String) in rows.reduce(0) { $0 + Int(num($1[k])) } }
        let n = max(1, sum("n"))
        let touched = rows.filter { num($0["seen"]) + num($0["solved"]) + num($0["tried"]) > 0 }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Çıkmışlar").font(.title2.weight(.semibold))
                Spacer()
                Text("\(touched)/\(rows.count) sınava başlandı").font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 22) {
                StatBig(v: "\(sum("seen"))", l: "incelenen soru\n(%\(sum("seen") * 100 / n))")
                StatBig(v: "\(sum("noted"))", l: "ders notuna\nbakılan")
                StatBig(v: "\(sum("solved"))", l: "5 aşamalı\nçözülen")
                StatBig(v: "\(sum("tried"))", l: "kendin\nçözdüğün")
                StatBig(v: sum("graded") > 0 ? "%\(sum("ok") * 100 / sum("graded"))" : "—", l: "kendi çözümünde\ndoğru")
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Sınav"); Text("Soru"); Text("İncelenen"); Text("Not"); Text("5'li çözüm"); Text("Kendin"); Text("Doğru")
                }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Array((showAll ? rows : Array(rows.prefix(12))).enumerated()), id: \.offset) { _, r in
                    let qn = max(1, Int(num(r["n"])))
                    let g = Int(num(r["graded"]))
                    GridRow {
                        Text(r["name"] as? String ?? "").lineLimit(1).frame(maxWidth: 260, alignment: .leading)
                        Text("\(qn)").monospacedDigit()
                        bar(Int(num(r["seen"])), qn, .blue)
                        Text("\(Int(num(r["noted"])))").monospacedDigit()
                        bar(Int(num(r["solved"])), qn, .purple)
                        bar(Int(num(r["tried"])), qn, .green)
                        Text(g > 0 ? "%\(Int(num(r["ok"])) * 100 / g)" : "—").monospacedDigit()
                    }.font(.callout)
                }
            }
            if rows.count > 12 { Button(showAll ? "Daha az" : "Tümü (\(rows.count))") { showAll.toggle() }.buttonStyle(.borderless) }
            Text("İncelenen: Çözüm ekranında en az 10 sn açık kalan soru · Not: o soru açıkken ders notu paneli açıldı · Kendin: Soru çöz/Deneme'de işaretlediğin")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(14).cardSurface(Theme.radius)
    }

    func bar(_ v: Int, _ n: Int, _ c: Color) -> some View {
        HStack(spacing: 5) {
            ProgressView(value: Double(v), total: Double(n)).frame(width: 54).tint(c)
            Text("\(v)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 26, alignment: .leading)
        }
    }
}
