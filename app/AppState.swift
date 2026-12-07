import Foundation
import SwiftUI

struct GeminiModel: Hashable { let id: String; let title: String; let efforts: [String] }

@MainActor
final class AppState: ObservableObject {
    // MARK: Kalıcı tercihler
    @AppStorage("donem") var donem: Int = 3
    @AppStorage("modul") var modul: Int = 2
    @AppStorage("mode") var modeRaw: String = SolveMode.birlikte.rawValue
    @AppStorage("tekilProvider") var tekilProvider: String = "claude"   // claude | gemini
    @AppStorage("tekilClaudeModel") var tekilClaudeModel: String = "opus"
    @AppStorage("tekilGeminiModel") var tekilGeminiModel: String = "gemini-pro-orchestrator-neon"
    @AppStorage("tekilEffort") var tekilEffort: String = "medium"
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
        case "claude": return Participant(provider: p, model: "opus", effort: hi ? "high" : "low", enabled: true)
        case "gpt": return Participant(provider: p, model: "default", effort: hi ? "high" : "medium", enabled: false)
        default: return Participant(provider: p, model: "gemini-pro-orchestrator-neon", effort: "medium", enabled: true)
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
        GeminiModel(id: "gemini-pro-orchestrator-neon", title: "Orchestrator (Neon)", efforts: [])
    ]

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

    init() { loadSolvedIndex() }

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
    }

    /// Son çözülen sorular (önbellekteki kayıtlardan, en yeni önce)
    func recentSolved(limit: Int = 6) -> [RecentItem] {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: Self.cacheDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >
                      ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        var out: [RecentItem] = []
        for f in files {
            guard out.count < limit, let d = try? Data(contentsOf: f),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let label = j["label"] as? String, let eid = j["exam_id"] as? String,
                  let qi = j["q_index"] as? Int else { continue }
            out.append(RecentItem(id: f.lastPathComponent, label: label, examName: j["exam_name"] as? String ?? "",
                                  examID: eid, examYear: j["exam_year"] as? String ?? "", lesson: j["lesson"] as? String ?? "",
                                  qIndex: qi, donem: j["donem"] as? Int ?? donem, modul: j["modul"] as? Int ?? modul,
                                  date: Date(timeIntervalSince1970: j["date"] as? Double ?? 0)))
        }
        return out
    }

    func openRecent(_ r: RecentItem) {
        if r.donem != donem || r.modul != modul { donem = r.donem; modul = r.modul; moduleChanged() }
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

    // MARK: - Çözüm

    private func cacheURL(_ key: String) -> URL { Self.cacheDir.appendingPathComponent(key + ".json") }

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
        guard let data = try? Data(contentsOf: cacheURL(key)),
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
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
        guard inflight[key] == nil, !FileManager.default.fileExists(atPath: cacheURL(key).path) else { return }
        startSolve(next, in: exam, key: key)
    }

    private func startSolve(_ q: Question, in exam: ExamFile, key: String) {
        var req: [String: Any] = sourcePayload
        req["note_id"] = nil   // yeni soruda dersi baştan bul
        req.merge(["question": q.text, "mode": mode.rawValue, "label": q.label, "exam": exam.name,
                   "explanation": q.explanation ?? ""]) { $1 }
        let parts = participantsPayload()
        req["participants"] = parts
        let modeTitle = mode.title + " · " + parts.map { p in
            AppState.providerTitle(p["provider"] as? String ?? "") + ((p["effort"] as? String).map { " \($0)" } ?? "")
        }.joined(separator: " + ")
        inflight[key] = InFlight()
        var failed = false

        Backend.run(["solve"], input: req, onEvent: { [weak self] e in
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
                let saved: [String: Any] = ["markdown": f.md, "mode": modeTitle, "lesson": f.lesson,
                                            "teacher": f.teacher, "note_file": f.noteFile, "note_id": f.noteID,
                                            "label": q.label, "exam_id": exam.id, "exam_name": exam.name,
                                            "exam_year": exam.year, "q_index": q.index, "q_number": q.number,
                                            "donem": self.donem, "modul": self.modul,
                                            "date": Date().timeIntervalSince1970]
                if let data = try? JSONSerialization.data(withJSONObject: saved) { try? data.write(to: self.cacheURL(key)) }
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
            if self.currentKey == key {
                self.solving = false
                // Ekrandaki soru bittiyse sıradakini önceden çöz
                if !failed { self.prefetch(after: q, in: exam) }
            }
        })
    }

    private func loadSolvedIndex() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: Self.cacheDir.path)) ?? []
        for f in files where f.hasSuffix(".json") {
            let base = String(f.dropLast(5))
            guard let us = base.lastIndex(of: "_"), let idx = Int(base[base.index(after: us)...]) else { continue }
            solvedNumbers[String(base[..<us]), default: []].insert(idx)
        }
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
        inp.merge(["lesson": l.lesson, "note_file": lessonNoteFile ?? "", "participants": participantsPayload()]) { $1 }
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
                   "message": msg, "participants": participantsPayload()]) { $1 }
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
        let url = cacheURL(key)
        guard let data = try? Data(contentsOf: url),
              var saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        saved["chat"] = chat.map { ["role": $0.role, "text": $0.text] }
        if let d = try? JSONSerialization.data(withJSONObject: saved) { try? d.write(to: url) }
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
