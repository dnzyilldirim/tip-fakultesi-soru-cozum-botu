import SwiftUI
import AppKit

/// Çalışma süresi sayacı. Uygulama öndeyken ve son 3 dakikada fare/klavye hareketi varken sayar;
/// hareket kesilince durur, hareket gelince kendiliğinden sürer. Süre gün × tür × ders olarak `study_time`'a yazılır.
@MainActor
final class StudyClock: ObservableObject {
    static let shared = StudyClock()
    static let idleLimit: TimeInterval = 180
    private static let tickEvery: TimeInterval = 5

    /// Bugünkü toplam (tüm modüller), saniye
    @Published private(set) var todaySecs: Double = 0
    @Published private(set) var paused = true

    weak var state: AppState?
    private var timer: Timer?
    private var last = Date()
    private var pending: [String: (kind: String, note: String, lesson: String, d: Int, m: Int, tab: Int, secs: Double)] = [:]
    private var seen: [String: (exam: String, secs: Double, note: Double)] = [:]
    private var lastFlush = Date()
    private var qLesson: (key: String, qid: String, note: String, lesson: String) = ("", "", "", "")

    func start(_ s: AppState) {
        state = s
        DB.shared.exec("""
            CREATE TABLE IF NOT EXISTS study_time (day TEXT, kind TEXT, note_id TEXT, lesson TEXT, donem INTEGER, modul INTEGER, tab INTEGER, secs REAL,
            PRIMARY KEY (day, kind, note_id, donem, modul, tab))
            """)
        // Çözüm ekranında soru başına inceleme süresi ve ders notunun açık kaldığı süre
        DB.shared.exec("CREATE TABLE IF NOT EXISTS qseen (qid TEXT PRIMARY KEY, exam_id TEXT, secs REAL, note_secs REAL, first REAL, last REAL)")
        reloadToday()
        timer = Timer.scheduledTimer(withTimeInterval: Self.tickEvery, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    static var idleSeconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func tick() {
        let now = Date()
        let dt = min(now.timeIntervalSince(last), Self.tickEvery * 2)   // uyku/uzun boşlukları sayma
        last = now
        let active = NSApp.isActive && Self.idleSeconds < Self.idleLimit
        if paused != !active { paused = !active }
        if AppState.day(now) != AppState.day(lastFlush) { flush(); todaySecs = 0 }
        guard active, dt > 0, let s = state else { return }
        let (kind, note, lesson, tab) = context(s)
        let k = "\(kind)|\(note)|\(s.donem)|\(s.modul)|\(tab)"
        var e = pending[k] ?? (kind, note, lesson, s.donem, s.modul, tab, 0)
        if kind == "cozum", !qLesson.qid.isEmpty, let ex = s.currentExam {
            var q = seen[qLesson.qid] ?? (ex.id, 0, 0)
            q.secs += dt
            if s.notePanel == "note" { q.note += dt }
            seen[qLesson.qid] = q
        }
        e.secs += dt
        pending[k] = e
        todaySecs += dt
        if now.timeIntervalSince(lastFlush) > 60 { flush() }
    }

    /// Şu an ne yapılıyor: çözüm · ders · soru · plan (+ ders sekmesi; çözümde not açıksa 7 = Not)
    private func context(_ s: AppState) -> (String, String, String, Int) {
        switch s.section {
        case .cozum:
            guard let ex = s.currentExam, let q = s.currentQuestion else { qLesson = ("", "", "", ""); return ("cozum", "", "", -1) }
            let key = "\(ex.id)#\(q.index)"
            if qLesson.key != key {
                let r = DB.shared.query("""
                    SELECT q.id, m.note_id, m.lesson FROM questions q LEFT JOIN mappings m ON m.qid = q.id
                    WHERE q.exam_id = ? AND q.q_index = ? LIMIT 1
                    """, [ex.id, q.index]).first
                qLesson = (key, r?["id"] as? String ?? "", r?["note_id"] as? String ?? "", r?["lesson"] as? String ?? "")
            }
            return ("cozum", qLesson.note, qLesson.lesson, s.notePanel == "note" ? LearnTab.note.rawValue : -1)
        case .ogren:
            let n = s.learnNote ?? ""
            return ("ders", n, lessonName(n), s.learnTab)
        case .calis:
            switch CalisTab(rawValue: s.calisTab) {
            case .solve, .review, .mock:
                let n = s.practiceNote ?? ""
                return ("soru", n, lessonName(n), -1)
            default: return ("plan", "", "", -1)
            }
        }
    }

    private var names: [String: String] = [:]
    private func lessonName(_ n: String) -> String {
        guard !n.isEmpty else { return "" }
        if let v = names[n] { return v }
        let v = DB.shared.query("SELECT lesson FROM chunks WHERE note_id = ? LIMIT 1", [n]).first?["lesson"] as? String ?? ""
        names[n] = v
        return v
    }

    func flush() {
        let day = AppState.day(lastFlush)
        for e in pending.values {
            DB.shared.exec("""
                INSERT INTO study_time VALUES (?,?,?,?,?,?,?,?)
                ON CONFLICT (day, kind, note_id, donem, modul, tab) DO UPDATE SET secs = secs + excluded.secs, lesson = excluded.lesson
                """, [day, e.kind, e.note, e.lesson, e.d, e.m, e.tab, e.secs])
        }
        let now = Date().timeIntervalSince1970
        for (qid, q) in seen {
            DB.shared.exec("""
                INSERT INTO qseen VALUES (?,?,?,?,?,?)
                ON CONFLICT (qid) DO UPDATE SET secs = secs + excluded.secs, note_secs = note_secs + excluded.note_secs, last = excluded.last
                """, [qid, q.exam, q.secs, q.note, now, now])
        }
        pending = [:]; seen = [:]
        lastFlush = Date()
    }

    private func reloadToday() {
        todaySecs = DB.shared.query("SELECT SUM(secs) AS s FROM study_time WHERE day = ?", [AppState.day(Date())]).first?["s"] as? Double ?? 0
    }

    static func fmt(_ secs: Double) -> String {
        let m = Int(secs / 60)
        return m >= 60 ? "\(m / 60) sa \(m % 60) dk" : "\(m) dk"
    }
    static let kinds: [(String, String, Color)] = [("ders", "Ders çalışma", .blue), ("soru", "Soru çözme", .green),
                                                   ("cozum", "5 aşamalı çözüm", .purple), ("plan", "Plan/diğer", .gray)]
}

/// Üst çubukta canlı sayaç
struct ClockBadge: View {
    @ObservedObject var clock = StudyClock.shared
    @AppStorage("dailyMinutes") private var goal = 240
    var body: some View {
        let done = clock.todaySecs / 60 >= Double(goal)
        HStack(spacing: 5) {
            Image(systemName: clock.paused ? "pause.circle" : done ? "checkmark.seal.fill" : "timer")
                .foregroundStyle(clock.paused ? Color.secondary : done ? Color.green : Color.accentColor)
            Text(StudyClock.fmt(clock.todaySecs)).font(.caption.monospacedDigit())
            ProgressView(value: min(1, clock.todaySecs / 60 / Double(max(1, goal)))).frame(width: 42).controlSize(.mini)
        }
        .padding(.horizontal, 9).padding(.vertical, 4).glassCapsule()
        .help(clock.paused ? "Sayaç duraklatıldı (3 dk hareket yok ya da uygulama arka planda). Hareket edince sürer." :
                "Bugünkü çalışma süresi · hedef \(goal) dk")
    }
}

