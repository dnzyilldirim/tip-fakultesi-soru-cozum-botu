import Foundation
import SQLite3

/// Yerel SQLite veritabanı (`<önbellek>/sorubot.db`). Şema: backend/schema.sql (arka uçla ortak).
/// Hızlı ve eşzamanlı okunması gereken işler (kayıtlı çözüm, son çözülenler) doğrudan buradan;
/// indeksleme, ısı haritası gibi ağır işler arka uç komutlarıyla yapılır.
final class DB {
    static let shared = DB()
    private var db: OpaquePointer?
    private let lock = NSLock()
    static let root: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(AppState.cacheName)
    static let url: URL = root.appendingPathComponent("sorubot.db")
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private init() {
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        guard sqlite3_open(Self.url.path, &db) == SQLITE_OK else { db = nil; return }
        sqlite3_busy_timeout(db, 4000)
        let schemaPath = (Bundle.main.resourcePath ?? "") + "/backend/schema.sql"
        if let schema = try? String(contentsOfFile: schemaPath, encoding: .utf8) {
            sqlite3_exec(db, schema, nil, nil, nil)
        }
        // Eski şemalara sonradan eklenen sütunlar (zaten varsa hata verir, yok sayılır)
        for s in ["ALTER TABLE plan ADD COLUMN donem INTEGER", "ALTER TABLE plan ADD COLUMN modul INTEGER",
                  "ALTER TABLE attempts ADD COLUMN mode TEXT", "ALTER TABLE questions ADD COLUMN multi INTEGER",
                  "ALTER TABLE cards ADD COLUMN stab REAL", "ALTER TABLE cards ADD COLUMN diff REAL", "ALTER TABLE cards ADD COLUMN last REAL",
                  "ALTER TABLE qreview ADD COLUMN stab REAL", "ALTER TABLE qreview ADD COLUMN diff REAL",
                  "ALTER TABLE questions ADD COLUMN key_src TEXT"] { sqlite3_exec(db, s, nil, nil, nil) }
        // Sütunlar eklendikten sonra şema (görünümler) bir kez daha: eski veritabanında ilk geçişte görünüm kurulamamış olabilir
        if let schema = try? String(contentsOfFile: schemaPath, encoding: .utf8) { sqlite3_exec(db, schema, nil, nil, nil) }
        migrateJSONSolutions()
    }

    // MARK: Genel

    @discardableResult
    func exec(_ sql: String, _ args: [Any?] = []) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let st = prepare(sql, args) else { return false }
        defer { sqlite3_finalize(st) }
        return sqlite3_step(st) == SQLITE_DONE
    }

    func query(_ sql: String, _ args: [Any?] = []) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        guard let st = prepare(sql, args) else { return [] }
        defer { sqlite3_finalize(st) }
        var rows: [[String: Any]] = []
        while sqlite3_step(st) == SQLITE_ROW {
            var r: [String: Any] = [:]
            for i in 0..<sqlite3_column_count(st) {
                let name = String(cString: sqlite3_column_name(st, i))
                switch sqlite3_column_type(st, i) {
                case SQLITE_INTEGER: r[name] = Int(sqlite3_column_int64(st, i))
                case SQLITE_FLOAT: r[name] = sqlite3_column_double(st, i)
                case SQLITE_TEXT: r[name] = String(cString: sqlite3_column_text(st, i))
                default: break
                }
            }
            rows.append(r)
        }
        return rows
    }

    private func prepare(_ sql: String, _ args: [Any?]) -> OpaquePointer? {
        guard let db else { return nil }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return nil }
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case let v as Int: sqlite3_bind_int64(st, idx, Int64(v))
            case let v as Double: sqlite3_bind_double(st, idx, v)
            case let v as Bool: sqlite3_bind_int64(st, idx, v ? 1 : 0)
            case let v as String: sqlite3_bind_text(st, idx, v, -1, Self.transient)
            default: sqlite3_bind_null(st, idx)
            }
        }
        return st
    }

    // MARK: Çözümler

    static let solutionCols = ["qid", "markdown", "mode", "answer", "lesson", "teacher", "note_file", "note_id", "label",
                               "exam_id", "exam_name", "exam_year", "q_index", "q_number", "donem", "modul", "chat", "date"]

    func saveSolution(_ s: [String: Any]) {
        var s = s
        if s["answer"] == nil, let md = s["markdown"] as? String { s["answer"] = Self.extractAnswer(md) }
        let cols = Self.solutionCols
        exec("INSERT OR REPLACE INTO solutions (\(cols.joined(separator: ","))) VALUES (\(cols.map { _ in "?" }.joined(separator: ",")))",
             cols.map { s[$0] })
        // 5 aşamalı çözümün şıkkı anahtarı olmayan kopyalara da yayılır (okurken her zaman önce çözüm kullanılır; PDF anahtarı kayıtta kalır)
        if let qid = s["qid"] as? String, let a = s["answer"] as? String, a.count == 1, "ABCDE".contains(a) {
            exec("""
                UPDATE questions SET answer_key = ?, key_src = 'cozum'
                WHERE (COALESCE(answer_key, '') = '' OR key_src IN ('cozum', 'model'))
                  AND (id = ? OR (text_hash IS NOT NULL AND text_hash = (SELECT text_hash FROM questions WHERE id = ?)))
                """, [a, qid, qid])
        }
    }

    func solution(_ qid: String) -> [String: Any]? {
        query("SELECT * FROM solutions WHERE qid = ?", [qid]).first.map { r in
            var r = r
            if let c = r["chat"] as? String, let d = c.data(using: .utf8) { r["chat"] = try? JSONSerialization.jsonObject(with: d) }
            return r
        }
    }

    func hasSolution(_ qid: String) -> Bool {
        !query("SELECT 1 FROM solutions WHERE qid = ?", [qid]).isEmpty
    }

    func saveChat(_ qid: String, _ chat: [[String: String]]) {
        let json = (try? JSONSerialization.data(withJSONObject: chat)).flatMap { String(data: $0, encoding: .utf8) }
        exec("UPDATE solutions SET chat = ? WHERE qid = ?", [json, qid])
    }

    /// "**Doğru cevap D) …" → "D"
    static func extractAnswer(_ md: String) -> String? {
        let pat = #"(?i)do[ğg]ru\s+cevap[\s\*:]*\(?([A-E])\)"#
        guard let r = md.range(of: pat, options: .regularExpression) else { return nil }
        return md[r].reversed().first { "ABCDE".contains($0) }.map(String.init)
    }

    // MARK: Eski önbellekten taşıma (solutions/*.json dosyaları yedek olarak yerinde kalır)

    private func migrateJSONSolutions() {
        guard (query("SELECT v FROM meta WHERE k = 'json_migrated'").first?["v"] as? String) == nil else { return }
        let fm = FileManager.default
        let dir = Self.root.appendingPathComponent("solutions")
        for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".json") {
            guard let d = try? Data(contentsOf: dir.appendingPathComponent(f)),
                  var j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            j["qid"] = String(f.dropLast(5))
            if let c = j["chat"], let cd = try? JSONSerialization.data(withJSONObject: c) { j["chat"] = String(data: cd, encoding: .utf8) }
            if j["date"] == nil {
                j["date"] = ((try? fm.attributesOfItem(atPath: dir.appendingPathComponent(f).path)[.modificationDate]) as? Date)?
                    .timeIntervalSince1970 ?? 0
            }
            saveSolution(j)
        }
        exec("INSERT OR REPLACE INTO meta (k, v) VALUES ('json_migrated', ?)", [ISO8601DateFormatter().string(from: Date())])
    }
}
