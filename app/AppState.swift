import Foundation
import SwiftUI

struct GeminiModel: Hashable { let id: String; let title: String; let efforts: [String] }

@MainActor
final class AppState: ObservableObject {
    // MARK: Kalıcı tercihler
    @AppStorage("donem") var donem: Int = 3
    @AppStorage("modul") var modul: Int = 2
    @AppStorage("mode") var modeRaw: String = SolveMode.birlikte.rawValue
    @AppStorage("tekilProvider") var tekilProvider: String = "gemini"   // claude | gemini
    @AppStorage("tekilClaudeModel") var tekilClaudeModel: String = "opus"
    @AppStorage("tekilGeminiModel") var tekilGeminiModel: String = "gemini-4-neon"
    @AppStorage("tekilEffort") var tekilEffort: String = "low"
    @AppStorage("tekilGptModel") var tekilGptModel: String = "default"
    @AppStorage("birlikteParts") private var birlikteRaw: String = ""
    @AppStorage("ekstraParts") private var ekstraRaw: String = ""
    @AppStorage("birlikteMain") var birlikteMain: String = "gemini"
    /// Çözümde NotebookLM'i kullan (yavaş, ~1 dk). Kapalıysa ders notu yerelde (Drive önbelleği) aranır.
    @AppStorage("useNotebookLM") var useNotebookLM: Bool = false
    @Published var prepareStatus = ""

    var mode: SolveMode {
        get {
            let m = SolveMode(rawValue: modeRaw) ?? .birlikte
            return (m != .tekil && availableProviders.count < 2) ? .tekil : m
        }
        set { modeRaw = newValue.rawValue; objectWillChange.send() }
    }
    var notebookTitle: String { "D\(donem) M\(modul)" }

    static let claudeModels = [("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]
    static let efforts = ["low", "medium", "high", "xhigh", "max"]
    static let providers = ["gemini", "claude", "gpt"]
    static func providerTitle(_ p: String) -> String { ["claude": "Claude", "gemini": "Gemini", "gpt": "GPT"][p] ?? p }
    @Published var gptModels: [GeminiModel] = [
        GeminiModel(id: "default", title: "Varsayılan (Codex)", efforts: ["low", "medium", "high", "xhigh"])
    ]

    func models(for provider: String) -> [GeminiModel] {
        switch provider {
        case "claude": return Self.claudeModels.map { GeminiModel(id: $0.0, title: $0.1, efforts: Self.efforts) }
        case "gpt": return gptModels
        default: return geminiModels
        }
    }
    /// Modelin desteklediği eforlar (boş = sabit)
    func efforts(provider: String, model: String) -> [String] {
        guard let m = models(for: provider).first(where: { $0.id == model }) else { return provider == "gemini" ? [] : Self.efforts }
        return Self.efforts.filter { m.efforts.contains($0) }
    }
    /// Ölçülen yavaş modeller için uyarı (aynı soruda ilk yazı / toplam)
    static func slowNote(provider: String, model: String) -> String? {
        if provider == "gemini" && model.hasPrefix("gemini-pro-orchestrator") { return "Yavaş: ilk yazı ~1 dk, toplam ~1,5 dk" }
        return nil
    }

    /// Drive bağlı (ya da hâlâ kontrol ediliyor)
    var driveReady: Bool {
        switch connections[.drive] ?? .unknown { case .ok, .checking, .unknown: return true; default: return false }
    }
    /// Eksik girişler: ekranda "Giriş yapmanız gerekmektedir" uyarısı için
    var missingLogins: [String] {
        let checking = connections.values.contains { $0 == .checking || $0 == .unknown }
        if checking { return [] }
        var out: [String] = []
        if connections[.drive] != .ok { out.append("Google Drive") }
        if availableProviders.isEmpty { out.append("en az bir yapay zekâ modeli (Claude, Gemini ya da GPT)") }
        return out
    }

    /// Giriş yapılmış model sağlayıcıları
    var availableProviders: [String] {
        Self.providers.filter { (connections[Service(rawValue: $0)!] ?? .unknown).present }
    }

    // MARK: Birlikte / Ekstra katılımcıları
    func parts(for mode: SolveMode) -> [Participant] {
        let raw = mode == .ekstra ? ekstraRaw : birlikteRaw
        if let d = raw.data(using: .utf8), let list = try? JSONDecoder().decode([Participant].self, from: d), !list.isEmpty {
            return Self.providers.map { p in list.first { $0.provider == p } ?? Self.defaultPart(p, mode) }
        }
        return Self.providers.map { Self.defaultPart($0, mode) }
    }
    static func defaultPart(_ p: String, _ mode: SolveMode) -> Participant {
        let hi = mode == .ekstra
        switch p {
        case "claude": return Participant(provider: p, model: "opus", effort: hi ? "high" : "low", enabled: false)
        case "gpt": return Participant(provider: p, model: "default", effort: hi ? "high" : "medium", enabled: false)
        default: return Participant(provider: p, model: hi ? "gemini-pro-orchestrator-neon" : "gemini-4-neon", effort: hi ? "medium" : "low", enabled: true)
        }
    }
    func setParts(_ list: [Participant], for mode: SolveMode) {
        let raw = (try? JSONEncoder().encode(list)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        if mode == .ekstra { ekstraRaw = raw } else { birlikteRaw = raw }
        objectWillChange.send()
    }

    /// Backend'e gidecek katılımcı listesi; ilk eleman ana model
    func participantsPayload() -> [[String: Any]] {
        func dict(_ p: Participant) -> [String: Any] {
            var d: [String: Any] = ["provider": p.provider, "model": p.model]
            if !efforts(provider: p.provider, model: p.model).isEmpty { d["effort"] = p.effort }
            return d
        }
        let avail = availableProviders
        if mode == .tekil {
            let prov = avail.contains(tekilProvider) ? tekilProvider : (avail.first ?? tekilProvider)
            let model = prov == "gemini" ? tekilGeminiModel : prov == "gpt" ? tekilGptModel : tekilClaudeModel
            return [dict(Participant(provider: prov, model: model, effort: tekilEffort, enabled: true))]
        }
        var list = parts(for: mode).filter { $0.enabled && avail.contains($0.provider) }
        if mode == .birlikte, let i = list.firstIndex(where: { $0.provider == birlikteMain }) {
            list.insert(list.remove(at: i), at: 0)
        }
        if list.isEmpty, let p = avail.first { list = [Self.defaultPart(p, mode)] }
        return list.map(dict)
    }

    /// Ders notu kaynağı: NotebookLM defteri > Drive'daki notlar > yok
    var sourcePayload: [String: Any] {
        let nlmOK = connections[.notebooklm] == .ok && !notebookMissing
        let driveOK = connections[.drive] == .ok
        let src = (nlmOK && (useNotebookLM || !driveOK)) ? "notebooklm" : (driveOK ? "drive" : (nlmOK ? "notebooklm" : "none"))
        var d: [String: Any] = ["source": src, "notebook": notebookTitle, "donem": donem, "modul": modul]
        if let id = lessonNoteID, !id.isEmpty { d["note_id"] = id }
        return d
    }
    @Published var geminiModels: [GeminiModel] = [
        GeminiModel(id: "gemini-4-neon", title: "Gemini 4 Neon", efforts: ["low", "medium", "high", "xhigh"]),
        GeminiModel(id: "gemini-4-hydrogen", title: "Gemini 4 Hydrogen", efforts: ["low", "medium", "high", "xhigh"]),
        GeminiModel(id: "gemini-4-carbon", title: "Gemini 4 Carbon", efforts: ["low", "medium", "high"]),
        GeminiModel(id: "gemini-pro-orchestrator-neon", title: "Orchestrator (Neon)", efforts: [])
    ]

    // MARK: Görev bazlı model seçimi (Ayarlar > Görev modelleri)
    enum ModelTask: String, CaseIterable, Identifiable {
        case summary, chat, index, conflict
        var id: String { rawValue }
        var title: String {
            switch self {
            case .summary: return "Ders özeti"
            case .chat: return "Sohbet"
            case .index: return "İndeksleme (belirsiz sorular)"
            case .conflict: return "Anahtarla çelişen sorular"
            }
        }
        var detail: String {
            switch self {
            case .summary: return "Not panelindeki özet"
            case .chat: return "Çözümün altındaki sorular"
            case .index: return "Notla eşleşmesi belirsiz soruların dersini bulur; ucuz model yeterli"
            case .conflict: return "Model cevabı cevap anahtarından farklıysa yeniden çözer"
            }
        }
        var fallback: Participant {
            switch self {
            case .index: return Participant(provider: "gemini", model: "gemini-4-hydrogen", effort: "low", enabled: true)
            case .conflict: return Participant(provider: "gemini", model: "gemini-pro-orchestrator-neon", effort: "medium", enabled: true)
            default: return Participant(provider: "gemini", model: "gemini-4-neon", effort: "low", enabled: true)
            }
        }
    }
    @AppStorage("taskModels") private var taskRaw: String = ""

    func taskModel(_ t: ModelTask) -> Participant {
        let d = (try? JSONDecoder().decode([String: Participant].self, from: Data(taskRaw.utf8))) ?? [:]
        return d[t.rawValue] ?? t.fallback
    }
    func setTaskModel(_ t: ModelTask, _ p: Participant) {
        var d = (try? JSONDecoder().decode([String: Participant].self, from: Data(taskRaw.utf8))) ?? [:]
        d[t.rawValue] = p
        taskRaw = (try? JSONEncoder().encode(d)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        objectWillChange.send()
    }
    /// Görevin modeli backend biçiminde; sağlayıcıya giriş yoksa giriş yapılmış ilk sağlayıcının varsayılanı
    func taskPayload(_ t: ModelTask) -> [[String: Any]] {
        var p = taskModel(t)
        let avail = availableProviders
        if !avail.contains(p.provider), let first = avail.first {
            p = first == "gemini" ? t.fallback : Self.defaultPart(first, .birlikte)
        }
        var d: [String: Any] = ["provider": p.provider, "model": p.model]
        if !efforts(provider: p.provider, model: p.model).isEmpty { d["effort"] = p.effort }
        return [d]
    }

    /// Bir kerelik: yeni varsayılan yönlendirme (çözüm Gemini 4 Neon low, Claude kapalı)
    @AppStorage("routingV1") private var routingV1 = false
    @AppStorage("routingV2") private var routingV2 = false
    private func applyRoutingDefaults() {
        // V2: eşleme/indeksleme yedek modeli Hydrogen (Neon'dan az token); Gemini API anahtarı varsa önce o kullanılır
        if !routingV2 {
            routingV2 = true
            let cur = taskModel(.index)
            if cur.provider == "gemini" && cur.model == "gemini-4-neon" {
                setTaskModel(.index, Participant(provider: "gemini", model: "gemini-4-hydrogen", effort: "low", enabled: true))
            }
        }
        guard !routingV1 else { return }
        routingV1 = true
        tekilProvider = "gemini"; tekilGeminiModel = "gemini-4-neon"; tekilEffort = "low"; birlikteMain = "gemini"
        var list = parts(for: .birlikte)
        for i in list.indices {
            if list[i].provider == "claude" { list[i].enabled = false }
            if list[i].provider == "gemini" { list[i].model = "gemini-4-neon"; list[i].effort = "low" }
        }
        setParts(list, for: .birlikte)
    }

    // MARK: Modüller
    @Published var modulesByDonem: [Int: [Int]] = [:]
    func modules(for d: Int) -> [Int] {
        let list = modulesByDonem[d] ?? []
        return list.isEmpty ? [modul] : list
    }

    // MARK: Not defterleri
    @Published var notebooks: Set<String>?          // nil = henüz bilinmiyor
    @Published var askCreateNotebook = false
    @Published var creatingNotebook = false
    @Published var createStatus = ""
    var notebookMissing: Bool { notebooks.map { !$0.contains(notebookTitle) } ?? false }

    // MARK: Bağlantılar
    @Published var connections: [Service: ConnState] =
        Dictionary(uniqueKeysWithValues: Service.allCases.map { ($0, .unknown) })

    // MARK: Çıkmışlar
    @Published var exams: [ExamFile] = []
    @Published var examsLoading = false
    @Published var examsError: String?
    @Published var selectedYear: String?
    var years: [String] {
        let ys = Array(Set(exams.map(\.year)))
        return ys.filter { $0 != "Toplu" }.sorted(by: >) + (ys.contains("Toplu") ? ["Toplu"] : [])
    }

    // MARK: Sekmeler
    @Published var tabs: [DocTab] = []
    @Published var activeTabID: UUID?
    var activeTab: DocTab? { tabs.first { $0.id == activeTabID } }

    // MARK: Sorular
    @Published var questionsByTab: [UUID: [Question]] = [:]
    @Published var parsingTab: UUID?
    @Published var selectedQuestion: Int?          // Question.index
    @Published var selectedLabel: String?
    @Published var solvedNumbers: [String: Set<Int>] = [:]

    // MARK: Çözüm
    @Published var solutionMarkdown: String = ""
    @Published var solutionStatus: String = ""
    @Published var solving = false

    // MARK: Ders / özet
    @Published var lesson: LessonInfo?
    @Published var lessonNoteFile: String?
    @Published var summaryMarkdown: String = ""
    @Published var summaryLoading = false
    @Published var noteLoading = false
    @Published var lessonNoteID: String?
    /// Sol alttaki not paneli: nil = gizli, "summary" = ders özeti, "note" = tam ders notu
    @Published var notePanel: String?

    // MARK: Sohbet (çözümün altında)
    @Published var chat: [ChatMessage] = []
    @Published var chatting = false
    @Published var chatScrollKey = 0
    private var currentKey: String?
    @Published var currentQuestion: Question?
    @Published var currentExam: ExamFile?
    /// Not sekmesinde gidilecek sayfa (0 tabanlı), dosya yoluna göre
    @Published var notePage: [String: Int] = [:]
    private var currentQuestionText = ""

    /// Önbellek klasörü adı (test kopyası Info.plist'te kendi adını verir; veriler karışmaz)
    nonisolated static let isolated = Bundle.main.object(forInfoDictionaryKey: "IsolatedProfile") as? Bool ?? false
    nonisolated static let profileHome = NSHomeDirectory() + "/Library/Application Support/" +
        (Bundle.main.object(forInfoDictionaryKey: "CacheFolder") as? String ?? "CikmisCozucu") + "/home"
    nonisolated static let cacheName = Bundle.main.object(forInfoDictionaryKey: "CacheFolder") as? String ?? "CikmisCozucu"

    static let cacheDir: URL = {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(cacheName)/solutions")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    init() { applyRoutingDefaults(); loadSolvedIndex(); startAutoCompile(); StudyClock.shared.start(self) }

    // MARK: - Sekmeler

    func open(_ kind: TabKind, title: String) {
        if let existing = tabs.first(where: { $0.kind == kind }) { activeTabID = existing.id; return }
        let t = DocTab(title: title, kind: kind)
        tabs.append(t)
        activeTabID = t.id
    }

    /// Sekme içeriğini günceller (ör. indirme bitince yerel yol eklenir)
    func replace(_ id: UUID, kind: TabKind) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[i] = DocTab(id: id, title: tabs[i].title, kind: kind)
    }

    func close(_ tab: DocTab) {
        guard let i = tabs.firstIndex(of: tab) else { return }
        tabs.remove(at: i)
        questionsByTab[tab.id] = nil
        if activeTabID == tab.id { activeTabID = tabs.isEmpty ? nil : tabs[max(0, i - 1)].id }
    }

    // MARK: - Bağlantılar ve modüller

    func checkConnections() {
        for s in Service.allCases { connections[s] = .checking }
        Backend.run(["check"], onEvent: handleCheckEvent) { [weak self] in
            guard let self else { return }
            for s in Service.allCases where self.connections[s] == .checking {
                self.connections[s] = .timeout("Yanıt gelmedi")
            }
            self.autoReconnect()
            if self.connections[.drive] == .ok { self.loadModules(); self.loadExams() }
        }
    }

    private var reconnectTried: Set<Service> = []
    /// Kopuk NotebookLM / Drive bağlantısını bir kez otomatik yeniden kurmayı dener
    private func autoReconnect() {
        for s in [Service.notebooklm, .drive] {
            if case .fail = connections[s], !reconnectTried.contains(s) {
                reconnectTried.insert(s)
                connections[s] = .checking
                Backend.run(["reconnect", s.rawValue], onEvent: handleCheckEvent) { [weak self] in
                    if self?.connections[.drive] == .ok { self?.loadModules(); self?.loadExams() }
                }
                return
            }
        }
    }

    func reconnectAll() {
        reconnectTried = []
        checkConnections()
    }

    func handleCheckEvent(_ e: [String: Any]) {
        switch e["type"] as? String {
        case "conn":
            guard let name = e["service"] as? String, let s = Service(rawValue: name) else { return }
            let msg = e["msg"] as? String ?? ""
            switch e["status"] as? String {
            case "ok": connections[s] = .ok
            case "timeout": connections[s] = .timeout(msg)
            case "absent": connections[s] = .absent(msg)
            default: connections[s] = .fail(msg.isEmpty ? "Bağlı değil" : msg)
            }
        case "modules":
            mergeModules(e["data"] as? [String: [Int]] ?? [:])
        case "notebooks":
            notebooks = Set(e["data"] as? [String] ?? [])
            if notebookMissing && !creatingNotebook { askCreateNotebook = true }
        case "gemini_models":
            let list = (e["data"] as? [[String: Any]] ?? []).compactMap { d -> GeminiModel? in
                guard let id = d["id"] as? String, let t = d["title"] as? String else { return nil }
                return GeminiModel(id: id, title: t, efforts: d["efforts"] as? [String] ?? [])
            }
            if !list.isEmpty { geminiModels = list }
        default: break
        }
    }

    private func mergeModules(_ data: [String: [Int]]) {
        for (k, v) in data {
            guard let d = Int(k) else { continue }
            modulesByDonem[d] = Array(Set((modulesByDonem[d] ?? []) + v)).sorted()
        }
    }

    func loadModules() {
        for d in 1...3 { Backend.run(["modules", "\(d)"], onEvent: handleCheckEvent) }
    }

    func moduleChanged() {
        if !modules(for: donem).contains(modul), let first = modulesByDonem[donem]?.first { modul = first }
        lesson = nil; summaryMarkdown = ""
        loadExams()
        if notebookMissing && !creatingNotebook && connections[.notebooklm] == .ok { askCreateNotebook = true }
    }

    func createNotebook() {
        creatingNotebook = true
        createStatus = "Başlıyor…"
        let d = donem, m = modul
        Backend.run(["create", "\(d)", "\(m)"], onEvent: { [weak self] e in
            guard let self else { return }
            switch e["type"] as? String {
            case "status": self.createStatus = e["text"] as? String ?? ""
            case "notebooks": self.notebooks = Set(e["data"] as? [String] ?? [])
            case "error": self.createStatus = "Hata: \(e["text"] as? String ?? "")"
            case "done": self.createStatus = "D\(d) M\(m) not defteri hazır"
            default: break
            }
        }, onExit: { [weak self] in self?.creatingNotebook = false })
    }

    // MARK: - Drive dönem klasörleri (kullanıcı seçer; tarama buradan başlar)
    static let rootsURL: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("\(cacheName)/drive_roots.json")
    @Published var driveRoots: [String: [String: String]] =
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: AppState.rootsURL)) as? [String: [String: String]]) ?? [:]
    @Published var pickingRootFor: Int?          // klasör seçici açık (dönem)

    func driveRootName(_ d: Int) -> String? { driveRoots[String(d)]?["name"] }

    func setDriveRoot(_ d: Int, id: String, name: String) {
        driveRoots[String(d)] = ["id": id, "name": name]
        try? FileManager.default.createDirectory(at: Self.rootsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: driveRoots) { try? data.write(to: Self.rootsURL) }
        // Eski tarama önbelleklerini temizle, yeniden tara
        let dir = Self.rootsURL.deletingLastPathComponent()
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        where f.hasPrefix("exams_d\(d)_") || f.hasPrefix("notes_d\(d)_") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
        }
        modulesByDonem[d] = nil
        Backend.run(["modules", "\(d)"], onEvent: handleCheckEvent)
        if d == donem { loadExams(refresh: true) }
    }

    // MARK: - Giriş ekranı
    @Published var showWelcome = true
    @AppStorage("onboarded") var onboarded = false

    struct RecentItem: Identifiable {
        let id: String
        let label, examName, examID, examYear, lesson: String
        let qIndex, donem, modul: Int
        let date: Date
        var noteID: String? = nil   // doluysa ders işlemi (not/kart/…); boşsa çözülen soru
        var tab: Int = 1
    }

    // MARK: Son işlemler (ders sekmesi) — giriş ekranı ve Çalışma'ya dönüşte kaldığı yerden devam
    func logLesson(_ noteID: String, lesson: String) {
        DB.shared.exec("CREATE TABLE IF NOT EXISTS activity (note_id TEXT PRIMARY KEY, lesson TEXT, tab INTEGER, donem INTEGER, modul INTEGER, date REAL)")
        DB.shared.exec("INSERT OR REPLACE INTO activity VALUES (?,?,?,?,?,?)", [noteID, lesson, learnTab, donem, modul, Date().timeIntervalSince1970])
    }

    func lastLesson() -> (String, Int)? {
        DB.shared.exec("CREATE TABLE IF NOT EXISTS activity (note_id TEXT PRIMARY KEY, lesson TEXT, tab INTEGER, donem INTEGER, modul INTEGER, date REAL)")
        guard let r = DB.shared.query("SELECT note_id, tab FROM activity WHERE donem = ? AND modul = ? ORDER BY date DESC LIMIT 1", [donem, modul]).first,
              let n = r["note_id"] as? String else { return nil }
        return (n, r["tab"] as? Int ?? 1)
    }

    /// Çalışma'ya geçiş: en son çalışılan ders ve sekmesi açılır (yoksa Bugün)
    func enterStudy() {
        if let (n, t) = lastLesson() { learnNote = n; learnTab = t; section = .ogren }
        else if learnNote != nil { section = .ogren }
        else { section = .calis }
    }

    /// Son işlemler: çözülen sorular + çalışılan dersler (en yeni önce)
    func recentActivity(limit: Int = 6) -> [RecentItem] {
        DB.shared.exec("CREATE TABLE IF NOT EXISTS activity (note_id TEXT PRIMARY KEY, lesson TEXT, tab INTEGER, donem INTEGER, modul INTEGER, date REAL)")
        let lessons = DB.shared.query("SELECT * FROM activity ORDER BY date DESC LIMIT ?", [limit]).map { j in
            RecentItem(id: "l:" + (j["note_id"] as? String ?? ""), label: "", examName: "", examID: "", examYear: "",
                       lesson: j["lesson"] as? String ?? "", qIndex: 0, donem: j["donem"] as? Int ?? donem, modul: j["modul"] as? Int ?? modul,
                       date: Date(timeIntervalSince1970: j["date"] as? Double ?? 0), noteID: j["note_id"] as? String, tab: j["tab"] as? Int ?? 1)
        }
        return Array((recentSolved(limit: limit) + lessons).sorted { $0.date > $1.date }.prefix(limit))
    }

    /// Son çözülen sorular (önbellekteki kayıtlardan, en yeni önce)
    func recentSolved(limit: Int = 6) -> [RecentItem] {
        DB.shared.query("SELECT * FROM solutions WHERE label IS NOT NULL AND exam_id IS NOT NULL AND q_index IS NOT NULL ORDER BY date DESC LIMIT ?", [limit]).map { j in
            RecentItem(id: j["qid"] as? String ?? "", label: j["label"] as? String ?? "", examName: j["exam_name"] as? String ?? "",
                       examID: j["exam_id"] as? String ?? "", examYear: j["exam_year"] as? String ?? "", lesson: j["lesson"] as? String ?? "",
                       qIndex: j["q_index"] as? Int ?? 0, donem: j["donem"] as? Int ?? donem, modul: j["modul"] as? Int ?? modul,
                       date: Date(timeIntervalSince1970: j["date"] as? Double ?? 0))
        }
    }

    func openRecent(_ r: RecentItem) {
        if r.donem != donem || r.modul != modul { donem = r.donem; modul = r.modul; moduleChanged() }
        if let n = r.noteID {   // ders işlemi: kalınan sekmeyle aç (not → Not, kart → Ders kartı …)
            learnNote = n; learnTab = r.tab; section = .ogren; showWelcome = false
            return
        }
        selectedYear = r.examYear
        openExam(ExamFile(id: r.examID, name: r.examName, year: r.examYear))
        guard let tab = activeTabID else { return }
        selectWhenParsed(tab: tab) { $0.index == r.qIndex }
        showWelcome = false
    }

    /// Sekmenin soruları ayrıştırılınca eşleşen soruyu seçer
    func selectWhenParsed(tab: UUID, left: Int = 40, _ match: @escaping (Question) -> Bool) {
        if let q = questionsByTab[tab]?.first(where: match),
           case .exam(let ef)? = tabs.first(where: { $0.id == tab })?.kind { select(q, in: ef); return }
        if left > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self.selectWhenParsed(tab: tab, left: left - 1, match) } }
    }

    // MARK: - Test modu (CIKMIS_DEMO="dosya adı|soru numarası")
    private var demoDone = false
    private func runDemoIfRequested() {
        guard !demoDone, let spec = ProcessInfo.processInfo.environment["CIKMIS_DEMO"] else { return }
        demoDone = true
        let parts = spec.split(separator: "|").map(String.init)
        guard let f = exams.first(where: { $0.name == parts[0] }) else { return }
        selectedYear = f.year
        openExam(f)
        guard parts.count > 1, let n = Int(parts[1]), let tab = activeTabID else { return }
        func trySelect(_ left: Int) {
            if let q = questionsByTab[tab]?.first(where: { $0.number == n }),
               case .exam(let ef)? = tabs.first(where: { $0.id == tab })?.kind { select(q, in: ef); return }
            if left > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { trySelect(left - 1) } }
        }
        trySelect(30)
    }

    /// Modülün ders notlarını ve çıkmışlarını arka planda önbelleğe alır (çözüm hızlı başlasın)
    private var preparing: Set<String> = []
    func prepareModule() {
        let d = donem, m = modul, key = "\(d)-\(m)"
        guard connections[.drive] == .ok, !preparing.contains(key) else { return }
        preparing.insert(key)
        Backend.run(["prepare", "\(d)", "\(m)"], onEvent: { [weak self] e in
            guard let self, self.donem == d, self.modul == m else { return }
            switch e["type"] as? String {
            case "status": self.prepareStatus = e["text"] as? String ?? ""
            case "prepare": self.prepareStatus = "Ders notları hazırlanıyor \(e["done"] as? Int ?? 0)/\(e["total"] as? Int ?? 0)"
            case "prepared": self.prepareStatus = ""
            case "error": self.prepareStatus = ""
            default: break
            }
        }, onExit: { [weak self] in self?.prepareStatus = "" })
    }

    // MARK: - Çıkmışlar

    func loadExams(refresh: Bool = false) {
        exams = []; selectedYear = nil; examsError = nil; examsLoading = true
        let d = donem, m = modul
        var args = ["exams", "\(d)", "\(m)"]
        if refresh { args.append("--refresh") }
        Backend.run(args, onEvent: { [weak self] e in
            guard let self, self.donem == d, self.modul == m else { return }
            if e["type"] as? String == "exams" {
                self.exams = (e["data"] as? [[String: Any]] ?? []).compactMap {
                    guard let id = $0["id"] as? String, let n = $0["name"] as? String, let y = $0["year"] as? String else { return nil }
                    return ExamFile(id: id, name: n, year: y)
                }
                self.selectedYear = self.years.first
                self.runDemoIfRequested()
                self.prepareModule()
                self.indexModule()   // yalnızca yeni sınavları / eşlenmemiş soruları işler; iş yoksa hemen döner
            } else if e["type"] as? String == "error" {
                self.examsError = e["text"] as? String
            }
        }, onExit: { [weak self] in self?.examsLoading = false })
    }

    func openExam(_ f: ExamFile) {
        open(.exam(f), title: f.name)
        guard let tabID = activeTabID else { return }
        if f.localPath != nil { parseQuestions(tabID: tabID, file: f); return }
        Backend.run(["download", f.id, f.name], onEvent: { [weak self] e in
            guard let self, e["type"] as? String == "file", let path = e["path"] as? String else { return }
            var nf = f; nf.localPath = path
            self.replace(tabID, kind: .exam(nf))
            self.parseQuestions(tabID: tabID, file: nf)
        })
    }

    private func parseQuestions(tabID: UUID, file: ExamFile) {
        guard let p = file.localPath else { return }
        parsingTab = tabID
        DispatchQueue.global().async {
            let qs = QuestionParser.parse(url: URL(fileURLWithPath: p))
            DispatchQueue.main.async {
                self.questionsByTab[tabID] = qs
                if self.parsingTab == tabID { self.parsingTab = nil }
            }
        }
    }

    // MARK: - Modül indeksleme (tüm sınavlar ayrıştırılır, sorular ders notu parçalarına eşlenir)
    @Published var indexing = false
    @Published var indexStatus = ""
    /// İndeks değişince artar: ısı haritası / benzer sorular gibi görünümler yenilenir
    @Published var indexVersion = 0

    /// mapped: işlenmiş (eşli + modül dışı), outside: Final/Büt'teki başka modül soruları
    func indexStats() -> (questions: Int, mapped: Int, outside: Int) { indexStats(donem, modul) }
    func indexStats(_ d: Int, _ m: Int) -> (questions: Int, mapped: Int, outside: Int) {
        let r = DB.shared.query("""
            SELECT COUNT(*) AS q, COUNT(m.qid) AS m, SUM(CASE WHEN m.method IN ('disi', 'yok') THEN 1 ELSE 0 END) AS o
            FROM questions q LEFT JOIN mappings m ON m.qid = q.id WHERE q.donem = ? AND q.modul = ? AND COALESCE(q.multi, 0) = 0
            """, [d, m]).first ?? [:]
        return (r["q"] as? Int ?? 0, r["m"] as? Int ?? 0, r["o"] as? Int ?? 0)
    }

    /// Aynı sınavın "işaretli" kopyası varsa yalnızca birini al (soru sayıları şişmesin)
    private func indexableExams() -> [ExamFile] { Self.indexable(exams) }
    static func indexable(_ exams: [ExamFile]) -> [ExamFile] {
        func base(_ n: String) -> String {
            n.lowercased().replacingOccurrences(of: "işaretli", with: "").replacingOccurrences(of: "isaretli", with: "")
                .replacingOccurrences(of: ".pdf", with: "").trimmingCharacters(in: .whitespaces)
        }
        var seen = Set<String>(), out: [ExamFile] = []
        for f in exams.sorted(by: { !$0.name.lowercased().contains("şaretli") && $1.name.lowercased().contains("şaretli") }) {
            let k = f.year + "|" + base(f.name)
            if seen.insert(k).inserted { out.append(f) }
        }
        return out
    }

    private func localExamPath(_ f: ExamFile) async -> String? {
        let ext = (f.name as NSString).pathExtension.isEmpty ? "pdf" : (f.name as NSString).pathExtension.lowercased()
        let path = DB.root.appendingPathComponent("files/\(f.id).\(ext)").path
        if let sz = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int, sz > 0 { return path }
        return await withCheckedContinuation { cont in
            var resumed = false
            Backend.run(["download", f.id, f.name], onEvent: { e in
                if !resumed, e["type"] as? String == "file", let p = e["path"] as? String { resumed = true; cont.resume(returning: p) }
            }, onExit: { if !resumed { resumed = true; cont.resume(returning: nil) } })
        }
    }

    /// En eski yıl: daha eski sınavlar / toplu dosyalardaki eski yıl bölümleri indekslenmez (kullanıcı isteği)
    static let minYear = 2018
    static func yearOf(_ s: String?) -> Int? {
        guard let s else { return nil }
        if let r = s.range(of: #"20\d{2}"#, options: .regularExpression) { return Int(s[r]) }
        if let r = s.range(of: #"'\s?\d{2}\b"#, options: .regularExpression) { return Int("20" + s[r].filter(\.isNumber)) }
        return nil
    }

    private func runBackend(_ args: [String], input: [String: Any], onEvent: @escaping ([String: Any]) -> Void) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            Backend.run(args, input: input, onEvent: onEvent, onExit: { cont.resume() })
        }
    }

    /// İndeksleme sırası: modüle özgü sınavlar (0), dönem sonu final/büt (1), toplu dosyalar (2)
    static func examRank(_ f: ExamFile) -> Int {
        if f.year == "Toplu" { return 2 }
        let n = f.name.lowercased(with: Locale(identifier: "tr")).folding(options: .diacriticInsensitive, locale: Locale(identifier: "tr"))
        return n.range(of: #"final|\bbut|butunleme"#, options: .regularExpression) != nil ? 1 : 0
    }

    /// force: daha önce ayrıştırılmış sınavları da yeniden ayrıştır ("Yenile")
    func indexModule(force: Bool = false) {
        guard !indexing, connections[.drive] == .ok, !exams.isEmpty else { return }
        let d = donem, m = modul
        if bgCompiling.map({ $0 == [d, m] }) == true { return }   // arka planda zaten derleniyor
        indexing = true
        Task { @MainActor in
            await self.compileModule(d: d, m: m, exams: self.exams, force: force, live: { self.donem == d && self.modul == m })
            self.indexing = false
            self.indexVersion += 1
        }
    }

    // MARK: Otomatik derleme (arka plan)
    /// NotebookLM'de "D<d> M<m>" defteri olan ve hiç derlenmemiş modüller sırayla arka planda derlenir. Açılışta ve 30 dk'da bir bakılır.
    /// Süren uzun işler (ders kartı, bilgi kartı üretimi): görünümden bağımsız; sekme değişse de sürer. anahtar → durum
    struct UndoReview { let id: Int; let box: Int; let due: Double; let stab: Double?; let diff: Double?; let last: Double? }
    @Published var lastReview: UndoReview?
    @Published var jobs: [String: String] = [:]
    @Published var jobResult: [String: String] = [:]
    @Published var bgCompiling: [Int]?
    @Published var bgStatus = ""
    private var autoStarted = false

    func startAutoCompile() {
        guard !autoStarted, !Self.isolated else { return }
        autoStarted = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000_000)   // açılıştaki işler (kontrol, sınav listesi, açık modül) önce
            while true {
                await self.autoCompileScan()
                try? await Task.sleep(nanoseconds: 1_800_000_000_000)
            }
        }
    }

    func autoCompileScan() async {
        guard connections[.drive] == .ok, connections[.notebooklm] == .ok, bgCompiling == nil else { return }
        var mods: [[Int]] = []
        await runBackend(["nbmodules"], input: [:]) { e in
            if e["type"] as? String == "nbmodules" { mods = e["data"] as? [[Int]] ?? [] }
        }
        for dm in mods where dm.count == 2 && meta("pipeline_v1_\(dm[0])_\(dm[1])") == nil {
            let (d, m) = (dm[0], dm[1])
            if indexing && donem == d && modul == m { continue }   // açık modül kendi indekslemesini yapıyor
            var list: [ExamFile] = []
            bgCompiling = [d, m]; bgStatus = "D\(d) M\(m) arka planda derleniyor…"
            await runBackend(["exams", "\(d)", "\(m)"], input: [:]) { e in
                if e["type"] as? String == "exams" {
                    list = (e["data"] as? [[String: Any]] ?? []).compactMap {
                        guard let id = $0["id"] as? String, let n = $0["name"] as? String, let y = $0["year"] as? String else { return nil }
                        return ExamFile(id: id, name: n, year: y)
                    }
                }
            }
            if !list.isEmpty { await compileModule(d: d, m: m, exams: list, live: { false }) }
            bgCompiling = nil; bgStatus = ""
            studyVersion += 1; indexVersion += 1
        }
    }

    /// Bir modülü baştan sona derler: sınavları ayrıştır → indeksle → model aşamaları. Açık modül için de arka plan için de kullanılır;
    /// live() false iken durum satırına yazmaz.
    func compileModule(d: Int, m: Int, exams: [ExamFile], force: Bool = false, live: @escaping () -> Bool) async {
        let done0 = Set(DB.shared.query("SELECT DISTINCT exam_id FROM questions WHERE donem = ? AND modul = ?", [d, m])
            .compactMap { $0["exam_id"] as? String })
        // Eski yıllar dışarıda; küçük dosyalar önce, büyük toplu (çoğu taranmış) dosyalar en sonda
        let list = Self.indexable(exams)
            .filter { f in (Int(f.year) ?? 9999) >= Self.minYear && (Self.yearOf(f.name).map { $0 >= Self.minYear } ?? true) }
            .filter { force || !done0.contains($0.id) }
            .sorted { (Self.examRank($0), $0.name) < (Self.examRank($1), $1.name) }
        let st = indexStats(d, m)
        // İndeksleyici sürümü değiştiyse (ör. v2: eşleme şeması/modül dışı) eşlemeler baştan kurulur
        let stale = st.questions > 0 && DB.shared.query("SELECT 1 FROM meta WHERE k = ?", ["index_v7_\(d)_\(m)"]).isEmpty
        let force = force || stale
        if list.isEmpty && st.mapped >= st.questions && !force && meta("pipeline_v1_\(d)_\(m)") == "\(st.questions)" { return }
        do {
            var done = 0, failed: String?
            if st.mapped < st.questions || force {
                // Yarıda kalmış eşlemeleri tamamla ("Yenile"de hepsini tazele)
                if live() { self.indexStatus = "Eşlemeler tamamlanıyor…" }
                await self.runBackend(["index"], input: ["donem": d, "modul": m, "exams": [], "remap": force ? (stale ? "keep_model" : "all") : "missing",
                                                         "modules": self.modules(for: d), "participants": self.taskPayload(.index)]) { e in
                    if live(), e["type"] as? String == "index" {
                        self.indexStatus = "\(e["stage"] as? String ?? "") \(e["done"] as? Int ?? 0)/\(e["total"] as? Int ?? 0)"
                    }
                }
                self.indexVersion += 1
            }
            for start in stride(from: 0, to: list.count, by: 4) {
                let group = Array(list[start..<min(start + 4, list.count)])
                if live() { self.indexStatus = "Sorular ayrıştırılıyor \(done)/\(list.count)" + (group.contains { $0.year == "Toplu" } ? " (toplu dosya, uzun sürebilir)" : "") }
                let parsed: [(ExamFile, [Question])] = await withTaskGroup(of: (ExamFile, [Question]).self) { g in
                    for f in group {
                        g.addTask {
                            guard let p = await self.localExamPath(f) else { return (f, []) }
                            let qs = await Task.detached { QuestionParser.parse(url: URL(fileURLWithPath: p)) }.value
                            return (f, qs)
                        }
                    }
                    var out: [(ExamFile, [Question])] = []
                    for await r in g { out.append(r) }
                    return out
                }
                let payload: [[String: Any]] = parsed.compactMap { f, qs in
                    let keep = qs.filter { q in Self.yearOf(q.section).map { $0 >= Self.minYear } ?? true }
                    guard !keep.isEmpty else { return nil }
                    return ["id": f.id, "name": f.name, "year": f.year, "questions": keep.map { q -> [String: Any] in
                        ["index": q.index, "number": q.number, "section": q.section ?? NSNull(), "page": q.page,
                         "text": q.text, "explanation": q.explanation ?? ""]
                    }]
                }
                done += group.count
                guard !payload.isEmpty else { continue }
                let prefix = "\(done)/\(list.count) sınav · "
                await self.runBackend(["index"], input: ["donem": d, "modul": m, "exams": payload,
                                                         "modules": self.modules(for: d), "participants": self.taskPayload(.index)]) { e in
                    guard live() else { return }
                    switch e["type"] as? String {
                    case "index": self.indexStatus = prefix + "\(e["stage"] as? String ?? "") \(e["done"] as? Int ?? 0)/\(e["total"] as? Int ?? 0)"
                    case "error": failed = e["text"] as? String
                    default: break
                    }
                }
                self.indexVersion += 1
                if failed != nil { break }
            }
            // Model aşamaları (ders seçimi, eski yıl notları, tekrar grupları): soru sayısı değiştiyse bir kez
            let sig = "\(self.indexStats(d, m).questions)"
            let key = "pipeline_v1_\(d)_\(m)"
            if failed == nil, self.meta(key) != sig, !self.availableProviders.isEmpty {
                if live() { self.indexStatus = "Dersler modelle eşleniyor…" }
                var ok = false
                await self.runBackend(["pipeline"], input: ["donem": d, "modul": m, "participants": self.taskPayload(.index)]) { e in
                    switch e["type"] as? String {
                    case "index": if live() { self.indexStatus = "\(e["stage"] as? String ?? "")…" }
                    case "pipeline": ok = true
                    default: break
                    }
                }
                if ok { self.setMeta(key, sig); self.studyVersion += 1 }
            }
            if live() { self.indexStatus = failed.map { "İndeksleme hatası: \($0)" } ?? "" }
        }
    }

    // MARK: - Çözüm


    /// Süren çözümler (soru anahtarına göre): ekranda olmasa da arka planda akar ve kaydedilir
    struct InFlight { var md = ""; var status = "Başlıyor…"; var lesson = "", teacher = "", noteFile = "", noteID = "" }
    @Published var inflight: [String: InFlight] = [:]
    /// Sonraki soruyu arka planda önceden çöz (tıklayınca anında açılır)
    @AppStorage("prefetchNext") var prefetchNext: Bool = true

    func select(_ q: Question, in exam: ExamFile, reSolve: Bool = false) {
        selectedQuestion = q.index
        selectedLabel = q.label
        let key = "\(exam.id)_\(q.index)"
        currentKey = key
        currentQuestionText = q.text
        currentQuestion = q
        currentExam = exam
        chat = []
        chatting = false

        if !reSolve, showCached(key) { prefetch(after: q, in: exam); return }

        if !reSolve, let f = inflight[key] {
            // Arka planda zaten çözülüyor (ör. önceden çözme): kaldığı yerden izle
            solutionMarkdown = f.md
            solutionStatus = f.status
            solving = true
            if !f.lesson.isEmpty { setLesson(f.lesson, teacher: f.teacher, noteFile: f.noteFile, noteID: f.noteID) }
            return
        }
        solutionMarkdown = ""
        solutionStatus = "Başlıyor…"
        solving = true
        startSolve(q, in: exam, key: key)
    }

    /// Kayıtlı çözümü ekrana getirir
    @discardableResult
    private func showCached(_ key: String) -> Bool {
        guard let saved = DB.shared.solution(key) else { return false }
        solutionMarkdown = saved["markdown"] as? String ?? ""
        solutionStatus = "Kayıtlı çözüm · \(saved["mode"] as? String ?? "")"
        solving = false
        if let l = saved["lesson"] as? String, !l.isEmpty {
            setLesson(l, teacher: saved["teacher"] as? String ?? "", noteFile: saved["note_file"] as? String,
                      noteID: saved["note_id"] as? String)
        }
        if let c = saved["chat"] as? [[String: String]] {
            chat = c.compactMap { d in d["role"].map { ChatMessage(role: $0, text: d["text"] ?? "") } }
        }
        return true
    }

    /// Sıradaki soruyu (kaydı yoksa ve çözülmüyorsa) arka planda çözer
    private func prefetch(after q: Question, in exam: ExamFile) {
        guard prefetchNext, let tab = tabs.first(where: { $0.kind == .exam(exam) })?.id ?? activeTabID,
              let qs = questionsByTab[tab], let i = qs.firstIndex(where: { $0.index == q.index }), i + 1 < qs.count
        else { return }
        let next = qs[i + 1]
        let key = "\(exam.id)_\(next.index)"
        guard inflight[key] == nil, !DB.shared.hasSolution(key) else { return }
        startSolve(next, in: exam, key: key)
    }

    // MARK: Tüm sınavı önceden çözme (arka plan kuyruğu, yalnızca ana model, aynı anda 2 soru)
    @Published var batchExam: String?
    @Published var batchTotal = 0
    @Published var batchDone = 0
    private var batchQueue: [(Question, ExamFile)] = []
    private var batchActive = 0
    private var batchProcs: [String: Process] = [:]
    private var cancelledKeys = Set<String>()

    func solveAll(_ exam: ExamFile) {
        guard batchExam == nil, let tab = tabs.first(where: { $0.kind == .exam(exam) })?.id,
              let qs = questionsByTab[tab] else { return }
        let todo = qs.filter { q in let k = "\(exam.id)_\(q.index)"; return inflight[k] == nil && !DB.shared.hasSolution(k) }
        guard !todo.isEmpty else { return }
        batchQueue = todo.map { ($0, exam) }
        batchExam = exam.id; batchTotal = todo.count; batchDone = 0
        for _ in 0..<2 { pumpBatch() }
    }

    /// Durdur: kuyruk boşalır ve süren çözümler de kesilir (Python + model alt süreçleri); yarım çözüm kaydedilmez
    func stopBatch() {
        batchQueue = []
        for (key, p) in batchProcs {
            cancelledKeys.insert(key)
            Self.killTree(p)
        }
        batchProcs = [:]
        batchExam = nil
    }

    static func killTree(_ p: Process) {
        guard p.isRunning else { return }
        let k = Process()
        k.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        k.arguments = ["-TERM", "-P", "\(p.processIdentifier)"]   // önce model CLI alt süreçleri
        try? k.run(); k.waitUntilExit()
        p.terminate()
    }

    private func pumpBatch() {
        guard batchExam != nil else { return }   // durduruldu
        guard !batchQueue.isEmpty else { if batchActive == 0 { batchExam = nil }; return }
        let (q, ex) = batchQueue.removeFirst()
        let key = "\(ex.id)_\(q.index)"
        if inflight[key] != nil || DB.shared.hasSolution(key) { batchDone += 1; pumpBatch(); return }
        batchActive += 1
        let main = Array(participantsPayload().prefix(1))
        startSolve(q, in: ex, key: key, partsOverride: main) { [weak self] in
            guard let self else { return }
            self.batchActive -= 1
            self.batchDone += 1
            self.pumpBatch()
        }
    }

    private func startSolve(_ q: Question, in exam: ExamFile, key: String,
                            partsOverride: [[String: Any]]? = nil, extra: [String: Any] = [:], onFinish: (() -> Void)? = nil) {
        var req: [String: Any] = sourcePayload
        req["note_id"] = nil   // yeni soruda dersi baştan bul
        let solveMode: SolveMode = partsOverride != nil ? .tekil : mode
        req.merge(["qid": key, "question": q.text, "mode": solveMode.rawValue, "label": q.label, "exam": exam.name,
                   "explanation": q.explanation ?? ""]) { $1 }
        req.merge(extra) { $1 }
        if let k = Self.answerKey(q) { req["answer_key"] = k }
        let parts = partsOverride ?? participantsPayload()
        req["participants"] = parts
        let modeTitle = solveMode.title + " · " + parts.map { p in
            AppState.providerTitle(p["provider"] as? String ?? "") + ((p["effort"] as? String).map { " \($0)" } ?? "")
        }.joined(separator: " + ")
        inflight[key] = InFlight()
        var failed = false

        let proc = Backend.run(["solve"], input: req, onEvent: { [weak self] e in
            guard let self, var f = self.inflight[key] else { return }
            let live = self.currentKey == key
            switch e["type"] as? String {
            case "status": f.status = e["text"] as? String ?? ""
            case "lesson":
                f.lesson = e["lesson"] as? String ?? ""; f.teacher = e["teacher"] as? String ?? ""
                f.noteFile = e["note_file"] as? String ?? ""; f.noteID = e["note_id"] as? String ?? ""
                if live { self.setLesson(f.lesson, teacher: f.teacher, noteFile: f.noteFile, noteID: f.noteID) }
            case "reset": f.md = ""
            case "delta": f.md += e["text"] as? String ?? ""
            case "error": f.status = "Hata: \(e["text"] as? String ?? "")"; failed = true
            case "done":
                let saved: [String: Any] = ["qid": key, "markdown": f.md, "mode": modeTitle, "lesson": f.lesson,
                                            "teacher": f.teacher, "note_file": f.noteFile, "note_id": f.noteID,
                                            "label": q.label, "exam_id": exam.id, "exam_name": exam.name,
                                            "exam_year": exam.year, "q_index": q.index, "q_number": q.number,
                                            "donem": self.donem, "modul": self.modul,
                                            "date": Date().timeIntervalSince1970]
                DB.shared.saveSolution(saved)
                self.solvedNumbers[exam.id, default: []].insert(q.index)
                f.status = "Tamamlandı · \(modeTitle)"
            default: break
            }
            self.inflight[key] = f
            if live {
                self.solutionStatus = f.status
                if e["type"] as? String == "delta" || e["type"] as? String == "reset" { self.solutionMarkdown = f.md }
            }
        }, onExit: { [weak self] in
            guard let self else { return }
            self.inflight[key] = nil
            self.batchProcs[key] = nil
            let cancelled = self.cancelledKeys.remove(key) != nil
            if cancelled { self.batchActive = max(0, self.batchActive - 1) } else { onFinish?() }
            if self.currentKey == key {
                self.solving = false
                if cancelled { self.solutionStatus = "Durduruldu" }
                // Ekrandaki soru bittiyse sıradakini önceden çöz
                if !failed && !cancelled { self.prefetch(after: q, in: exam) }
            }
        })
        if onFinish != nil { batchProcs[key] = proc }
    }

    private func loadSolvedIndex() {
        for r in DB.shared.query("SELECT qid FROM solutions") {
            guard let base = r["qid"] as? String, let us = base.lastIndex(of: "_"),
                  let idx = Int(base[base.index(after: us)...]) else { continue }
            solvedNumbers[String(base[..<us]), default: []].insert(idx)
        }
    }

    // MARK: - Doğruluk ve güven (madde 6–10)

    /// PDF'teki cevap anahtarı harfi (ayrıştırıcının "Cevap: X" açıklaması)
    static func answerKey(_ q: Question?) -> String? {
        guard let e = q?.explanation, let r = e.range(of: #"^Cevap:\s*([A-E])"#, options: .regularExpression) else { return nil }
        return String(e[r].last!)
    }

    struct Trust {
        enum Label { case verified, notInNote, conflict, unknown }
        var label: Label
        var key: String?, answer: String?
        var lesson: String?, noteID: String?, noteName: String?, page: Int?
        var quote: String?
        var noteYear: Int?, questionYear: Int?
    }

    /// Seçili sorunun güven bilgisi (çözüm metni + cevap anahtarı + indeks eşlemesi)
    func trust() -> Trust? {
        guard let q = currentQuestion, let ex = currentExam, !solutionMarkdown.isEmpty, !solving else { return nil }
        let key = Self.answerKey(q), answer = DB.extractAnswer(solutionMarkdown)
        let qid = "\(ex.id)_\(q.index)"
        let m = DB.shared.query("""
            SELECT m.method, m.lesson, m.note_id, c.page, c.text, c.note_name FROM mappings m
            LEFT JOIN chunks c ON c.note_id = m.note_id AND c.idx = m.chunk_idx WHERE m.qid = ?
            """, [qid]).first
        var t = Trust(label: .unknown, key: key, answer: answer)
        t.lesson = m?["lesson"] as? String
        t.noteID = m?["note_id"] as? String
        t.noteName = m?["note_name"] as? String
        if let p = m?["page"] as? Int, p > 0 { t.page = p }
        if let text = m?["text"] as? String { t.quote = Self.bestSentence(text, for: q.text) }
        t.questionYear = Self.yearOf(q.section) ?? Int(ex.year) ?? Self.yearOf(ex.name)
        if let nid = t.noteID { t.noteYear = noteYear(nid) }
        let lower = solutionMarkdown.lowercased()
        let saysMissing = lower.contains("ders notunda geçmiyor") || lower.contains("notta geçmiyor") || lower.contains("notta yok")
        if let k = key, let a = answer, k != a { t.label = .conflict }
        else if saysMissing || m?["method"] as? String == "disi" || (m != nil && t.noteID == nil) { t.label = .notInNote }
        else if m != nil { t.label = .verified }
        return t
    }

    /// Not parçasından soruyla en çok örtüşen cümle
    static func bestSentence(_ chunk: String, for question: String) -> String? {
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().split { !$0.isLetter }.filter { $0.count >= 4 }.map { String($0.prefix(6)) })
        }
        let qw = words(question)
        let sentences = chunk.replacingOccurrences(of: "\n", with: " ")
            .components(separatedBy: CharacterSet(charactersIn: ".;!?•"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count > 25 }
        guard let best = sentences.max(by: { words($0).intersection(qw).count < words($1).intersection(qw).count }) else { return nil }
        return best.count > 280 ? String(best.prefix(277)) + "…" : best
    }

    /// Notun ait olduğu yıl (Drive'daki dönem klasörü; notes_d*_m*.json "year" alanı)
    func noteYear(_ id: String) -> Int? {
        let url = DB.root.appendingPathComponent("notes_d\(donem)_m\(modul).json")
        guard let d = try? Data(contentsOf: url), let list = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return nil }
        return list.first { $0["id"] as? String == id }?["year"] as? Int
    }

    /// Kaynak alıntısına tıklayınca ders notunu ilgili sayfada açar
    func openSource(_ t: Trust) {
        guard let id = t.noteID else { return }
        let name = t.noteName ?? "not.pdf"
        let title = "Not: " + (t.lesson ?? name)
        let page = max(0, (t.page ?? 1) - 1)
        let path = DB.root.appendingPathComponent("files/\(id).pdf").path
        if FileManager.default.fileExists(atPath: path) {
            notePage[path] = page
            open(.note(title: t.lesson ?? name, path: path), title: title)
            return
        }
        Backend.run(["download", id, name.lowercased().hasSuffix(".pdf") ? name : name + ".pdf"], onEvent: { [weak self] e in
            guard let self, e["type"] as? String == "file", let p = e["path"] as? String else { return }
            self.notePage[p] = page
            self.open(.note(title: t.lesson ?? name, path: p), title: title)
        })
    }

    /// Anahtarla çelişki ya da "yanlış" bildirimi: görev modelinde (varsayılan Orchestrator) yeniden çöz
    func reSolveChecked(feedback: String? = nil) {
        guard let q = currentQuestion, let ex = currentExam, !solving else { return }
        let key = "\(ex.id)_\(q.index)"
        let old = DB.extractAnswer(solutionMarkdown)
        var extra: [String: Any] = ["previous_answer": old ?? ""]
        if let f = feedback {
            DB.shared.exec("INSERT INTO feedback (qid, reason, old_answer, date) VALUES (?, ?, ?, ?)",
                           [key, f, old, Date().timeIntervalSince1970])
            extra["feedback"] = f.isEmpty ? "(gerekçe yazılmadı)" : f
        }
        solutionMarkdown = ""
        solutionStatus = "Başlıyor…"
        solving = true
        chat = []
        startSolve(q, in: ex, key: key, partsOverride: taskPayload(.conflict), extra: extra)
    }

    // MARK: - Isı haritası (madde 18) ve tekrar eden / benzer sorular (15–16)

    struct HeatMark: Hashable { let page: Int; let firstLine: String; let count: Int; let level: Double }
    /// Not PDF'i yolu → işaretler (not sekmesi açılırken doldurulur)
    @Published var noteHeat: [String: [HeatMark]] = [:]

    struct LessonHeat: Identifiable { let id: String; let lesson: String; let count: Int; let years: String }
    struct ParaHeat: Identifiable { let id: Int; let page: Int; let text: String; let count: Int; let years: String; let qids: [String] }

    /// Modülün dersleri, benzersiz soru sayısına göre (aynı soru farklı yıllarda bir kez sayılır)
    func lessonHeat() -> [LessonHeat] {
        DB.shared.query("""
            SELECT note_id AS id, MAX(lesson) AS lesson, COUNT(DISTINCT uq) AS n, GROUP_CONCAT(DISTINCT exam_year) AS yrs
            FROM solid WHERE donem = ? AND modul = ? GROUP BY note_id ORDER BY n DESC
            """, [donem, modul]).map {
            LessonHeat(id: $0["id"] as? String ?? "", lesson: $0["lesson"] as? String ?? "", count: $0["n"] as? Int ?? 0,
                       years: ($0["yrs"] as? String ?? "").split(separator: ",").sorted().joined(separator: ", "))
        }
    }

    /// Notun paragrafları ve her birine eşlenen benzersiz soru sayısı
    func paraHeat(_ noteID: String) -> [ParaHeat] {
        let counts = DB.shared.query("""
            SELECT chunk_idx AS idx, COUNT(DISTINCT uq) AS n, GROUP_CONCAT(DISTINCT exam_year) AS yrs, GROUP_CONCAT(qid) AS qids,
                   COUNT(DISTINCT exam_year) AS ny
            FROM solid WHERE note_id = ? GROUP BY chunk_idx
            """, [noteID])
        var by: [Int: [String: Any]] = [:]
        for c in counts { if let i = c["idx"] as? Int { by[i] = c } }
        return DB.shared.query("SELECT idx, page, text FROM chunks WHERE note_id = ? AND donem = ? ORDER BY idx", [noteID, donem]).map { r in
            let i = r["idx"] as? Int ?? 0, c = by[i]
            return ParaHeat(id: i, page: r["page"] as? Int ?? 0, text: r["text"] as? String ?? "", count: c?["n"] as? Int ?? 0,
                            years: (c?["yrs"] as? String ?? "").split(separator: ",").sorted().joined(separator: ", "),
                            qids: (c?["qids"] as? String ?? "").split(separator: ",").map(String.init))
        }
    }

    @Published var section: AppSection = .cozum
    /// Ders öğrenme sekmesinde seçili not; soru çalışmasında süzülecek not (nil = tüm modül)
    @Published var learnNote: String?
    @Published var practiceNote: String?
    @Published var learnTab = 1
    @Published var calisTab = 0
    /// Plan/ders/çalışma görünümleri DB yazınca artar
    @Published var studyVersion = 0
    /// Isı haritası sekmesinde seçili ders notu
    @Published var heatNote: String?
    /// Isı haritası sekmesinin sağındaki not PDF'i (yol) ve gidilecek sayfa
    @Published var heatPDF: String?

    func openHeatmap(noteID: String? = nil) {
        if let n = noteID { heatNote = n; learnNote = n }
        learnTab = LearnTab.heat.rawValue
        section = .ogren
    }

    /// Notu ısı haritası işaretleriyle açar (isteğe bağlı sayfaya gider)
    func openNoteWithHeat(_ noteID: String, lesson: String, page: Int?) {
        let paras = paraHeat(noteID)
        let maxN = Double(paras.map(\.count).max() ?? 1)
        let marks = paras.filter { $0.count > 0 && $0.page > 0 }.map { p in
            HeatMark(page: p.page - 1, firstLine: String(p.text.split(separator: "\n").first?.prefix(60) ?? ""),
                     count: p.count, level: Double(p.count) / max(1, maxN))
        }
        let name = DB.shared.query("SELECT note_name FROM chunks WHERE note_id = ? LIMIT 1", [noteID]).first?["note_name"] as? String ?? "not.pdf"
        let path = DB.root.appendingPathComponent("files/\(noteID).pdf").path
        let show = { (p: String) in
            self.noteHeat[p] = marks
            if let pg = page { self.notePage[p] = max(0, pg - 1) }
            self.heatPDF = p     // ısı haritası sekmesinin sağında açılır; çözüm ekranına dokunulmaz
        }
        if FileManager.default.fileExists(atPath: path) { show(path); return }
        Backend.run(["download", noteID, name.lowercased().hasSuffix(".pdf") ? name : name + ".pdf"], onEvent: { e in
            if e["type"] as? String == "file", let p = e["path"] as? String { show(p) }
        })
    }

    /// Çözüm ekranındaki kısa sıklık bilgisi
    struct Frequency { let lesson: String; let lessonCount: Int; let moduleCount: Int; let paraCount: Int; let years: String; let repeats: Int }

    func frequency() -> Frequency? {
        guard let q = currentQuestion, let ex = currentExam else { return nil }
        let qid = "\(ex.id)_\(q.index)"
        guard let m = DB.shared.query("SELECT note_id, chunk_idx, lesson FROM mappings WHERE qid = ? AND note_id IS NOT NULL", [qid]).first,
              let nid = m["note_id"] as? String else { return nil }
        let one = { (sql: String, args: [Any?]) -> [String: Any] in DB.shared.query(sql, args).first ?? [:] }
        let les = one("""
            SELECT COUNT(DISTINCT uq) AS n, GROUP_CONCAT(DISTINCT exam_year) AS yrs FROM solid WHERE note_id = ?
            """, [nid])
        let mod = one("""
            SELECT COUNT(DISTINCT uq) AS n FROM solid WHERE donem = ? AND modul = ?
            """, [donem, modul])
        let para = one("""
            SELECT COUNT(DISTINCT uq) AS n FROM solid WHERE note_id = ? AND chunk_idx = ?
            """, [nid, m["chunk_idx"]])
        let rep = one("""
            SELECT COUNT(DISTINCT o.exam_id) AS n FROM qgroups g JOIN qgroups g2 ON g2.gid = g.gid AND g2.qid != g.qid
            JOIN questions o ON o.id = g2.qid WHERE g.qid = ? AND g.kind = 'ayni' AND o.exam_id != ? AND COALESCE(o.multi, 0) = 0
            """, [qid, ex.id])
        return Frequency(lesson: m["lesson"] as? String ?? "", lessonCount: les["n"] as? Int ?? 0, moduleCount: mod["n"] as? Int ?? 0,
                         paraCount: para["n"] as? Int ?? 0,
                         years: (les["yrs"] as? String ?? "").split(separator: ",").sorted().joined(separator: ", "),
                         repeats: rep["n"] as? Int ?? 0)
    }

    /// Paragrafa eşlenen sorular (ısı haritasında "neden bu sayı?")
    func paraQuestions(_ qids: [String]) -> [Related] {
        guard !qids.isEmpty else { return [] }
        return DB.shared.query("SELECT id, exam_id, exam_name, exam_year, q_index, label FROM questions WHERE id IN (\(qids.map { _ in "?" }.joined(separator: ","))) ORDER BY exam_year, exam_name, q_index", qids).map {
            Related(id: $0["id"] as? String ?? "", kind: "", examID: $0["exam_id"] as? String ?? "", examName: $0["exam_name"] as? String ?? "",
                    examYear: $0["exam_year"] as? String ?? "", qIndex: $0["q_index"] as? Int ?? 0, label: $0["label"] as? String ?? "")
        }
    }

    struct Related: Identifiable { let id: String; let kind: String; let examID: String; let examName: String; let examYear: String; let qIndex: Int; let label: String }

    /// Seçili sorunun tekrarları (aynı soru) ve benzerleri (aynı kavram), diğer sınavlardan
    func related() -> [Related] {
        guard let q = currentQuestion, let ex = currentExam else { return [] }
        let qid = "\(ex.id)_\(q.index)"
        return DB.shared.query("""
            SELECT q.id, g2.kind, q.exam_id, q.exam_name, q.exam_year, q.q_index, q.label
            FROM qgroups g1 JOIN qgroups g2 ON g2.gid = g1.gid AND g2.qid != g1.qid JOIN questions q ON q.id = g2.qid
            WHERE g1.qid = ? AND q.exam_id != ? AND COALESCE(q.multi, 0) = 0 ORDER BY g2.kind, q.exam_year
            """, [qid, ex.id]).reduce(into: [Related]()) { acc, r in
            let id = r["id"] as? String ?? ""
            if acc.contains(where: { $0.id == id }) { return }   // aynı soru hem "ayni" hem "benzer" grubunda: bir kez
            acc.append(Related(id: id, kind: r["kind"] as? String ?? "", examID: r["exam_id"] as? String ?? "",
                               examName: r["exam_name"] as? String ?? "", examYear: r["exam_year"] as? String ?? "",
                               qIndex: r["q_index"] as? Int ?? 0, label: r["label"] as? String ?? ""))
        }
    }

    func openRelated(_ r: Related) {
        section = .cozum
        let f = exams.first { $0.id == r.examID } ?? ExamFile(id: r.examID, name: r.examName, year: r.examYear)
        selectedYear = f.year
        openExam(f)
        guard let tab = activeTabID else { return }
        selectWhenParsed(tab: tab) { $0.index == r.qIndex }
    }

    private var repeatCache: [String: Set<Int>] = [:]
    private var repeatCacheVersion = -1
    /// Sınavda başka yıllarda da çıkmış (aynı) soruların sıra numaraları: şeritte işaretlenir
    func repeatedIndices(_ examID: String) -> Set<Int> {
        if repeatCacheVersion != indexVersion { repeatCache = [:]; repeatCacheVersion = indexVersion }
        if let c = repeatCache[examID] { return c }
        let s = Set(DB.shared.query("""
            SELECT DISTINCT q.q_index FROM questions q JOIN qgroups g ON g.qid = q.id AND g.kind = 'ayni'
            JOIN qgroups g2 ON g2.gid = g.gid AND g2.qid != g.qid JOIN questions o ON o.id = g2.qid AND o.exam_id != q.exam_id AND COALESCE(o.multi, 0) = 0
            WHERE q.exam_id = ?
            """, [examID]).compactMap { $0["q_index"] as? Int })
        repeatCache[examID] = s
        return s
    }

    // MARK: - Ders notu ve özet

    func openNote() {
        guard let l = lesson, let name = lessonNoteFile, !name.isEmpty else { return }
        notePanel = "note"
        if l.notePath != nil { return }
        noteLoading = true
        var inp: [String: Any] = ["name": name]
        if let id = lessonNoteID, !id.isEmpty { inp["note_id"] = id }
        Backend.run(["notefile"], input: inp, onEvent: { [weak self] e in
            guard let self else { return }
            if e["type"] as? String == "file", let p = e["path"] as? String {
                self.lesson?.notePath = p
            } else if e["type"] as? String == "error" {
                self.solutionStatus = e["text"] as? String ?? ""
            }
        }, onExit: { [weak self] in self?.noteLoading = false })
    }

    func summarize() {
        guard let l = lesson else { return }
        notePanel = "summary"
        if !summaryMarkdown.isEmpty || summaryLoading { return }
        summaryLoading = true
        summaryMarkdown = ""
        var inp = sourcePayload
        inp.merge(["lesson": l.lesson, "note_file": lessonNoteFile ?? "", "participants": taskPayload(.summary)]) { $1 }
        Backend.run(["summary"], input: inp,
                    onEvent: { [weak self] e in
            if e["type"] as? String == "summary" { self?.summaryMarkdown = e["markdown"] as? String ?? "" }
            if e["type"] as? String == "error" { self?.summaryMarkdown = "_Özet alınamadı: \(e["text"] as? String ?? "")_" }
        }, onExit: { [weak self] in self?.summaryLoading = false })
    }

    /// Ders değişince not/özet sıfırlanır; açık panel yeni dersin içeriğini yükler
    func setLesson(_ name: String, teacher: String, noteFile: String?, noteID: String?) {
        if lesson?.lesson == name { return }
        lesson = LessonInfo(lesson: name, teacher: teacher, notePath: nil)
        lessonNoteFile = noteFile
        lessonNoteID = noteID
        summaryMarkdown = ""
        if notePanel == "note" { openNote() } else if notePanel == "summary" { summarize() }
    }

    /// Panel içeriğini sağdaki PDF alanına sekme olarak gönderir
    func expandNotePanel() {
        guard let l = lesson else { return }
        if notePanel == "note", let p = l.notePath {
            open(.note(title: l.lesson, path: p), title: "Not: \(l.lesson)")
        } else {
            if summaryMarkdown.isEmpty && !summaryLoading { summarize() }
            open(.summary(title: l.lesson, markdown: ""), title: "Özet: \(l.lesson)")
        }
    }

    // MARK: - Sohbet

    func sendChat(_ text: String) {
        let msg = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty, let key = currentKey, !chatting else { return }
        let history = chat.map { ["role": $0.role, "text": $0.text] }
        chat.append(ChatMessage(role: "user", text: msg))
        chat.append(ChatMessage(role: "assistant", text: ""))
        chatting = true
        chatScrollKey += 1
        var req = sourcePayload
        req.merge(["question": currentQuestionText, "solution": solutionMarkdown, "history": history,
                   "message": msg, "participants": taskPayload(.chat)]) { $1 }
        Backend.run(["chat"], input: req, onEvent: { [weak self] e in
            guard let self, self.currentKey == key, let i = self.chat.indices.last else { return }
            switch e["type"] as? String {
            case "status": self.solutionStatus = e["text"] as? String ?? ""
            case "delta": self.chat[i].text += e["text"] as? String ?? ""
            case "error": self.chat[i].text += "\n\n_Hata: \(e["text"] as? String ?? "")_"
            case "done": self.solutionStatus = "Yanıtlandı"
            default: break
            }
        }, onExit: { [weak self] in
            guard let self, self.currentKey == key else { return }
            self.chatting = false
            self.saveChat(key)
        })
    }

    private func saveChat(_ key: String) {
        DB.shared.saveChat(key, chat.map { ["role": $0.role, "text": $0.text] })
    }

    // MARK: - Hesaplara giriş

    func login(_ s: Service) {
        func terminal(_ cmd: String) {
            let esc = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            let script = "tell application \"Terminal\"\nactivate\ndo script \"\(esc)\"\nend tell"
            NSAppleScript(source: script)?.executeAndReturnError(nil)
        }
        let home = NSHomeDirectory()
        // Test kopyasında girişler boş profile yazılır
        let pre = Self.isolated ? Backend.profileEnv.map { "export \($0.key)=\"\($0.value)\"" }.sorted().joined(separator: "; ") + "; " : ""
        switch s {
        case .notebooklm, .drive:
            connections[s] = .checking
            Backend.run(["reconnect", s.rawValue], onEvent: handleCheckEvent) { [weak self] in
                if self?.connections[.drive] == .ok { self?.loadModules(); self?.loadExams() }
            }
        case .claude where !Self.isolated:
            // Terminal yok: arka uç girişi başlatır, giriş sayfası tarayıcıda açılır, bitince bağlantı yenilenir
            connections[.claude] = .checking
            Backend.run(["reconnect", "claude"], onEvent: handleCheckEvent)
        case .claude:
            terminal(pre + "\(home)/.local/bin/claude auth login")
        case .gemini:
            if Self.isolated { terminal(pre + "\(home)/.gemini/bin/agy") }
            else { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Antigravity.app")) }
        case .gpt:
            terminal(pre + "export PATH=\"$(ls -d $HOME/.nvm/versions/node/*/bin | tail -1):/opt/homebrew/bin:$PATH\"; command -v codex >/dev/null || npm install -g @openai/codex; codex login")
        }
    }
}
