import Foundation

/// Ayrıştırıcı testi: handoff/parser-beklenen.json (Gemini hazırlar, git'e girmez) ile QuestionParser çıktısını karşılaştırır.
/// Ekrana yalnızca sayılar yazılır; ayrıntılı farklar (soru metni içerir) handoff/parser-test-sonuc.md'ye gider.
@main
struct ParserTest {
    static func norm(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: Locale(identifier: "tr"))
            .replacingOccurrences(of: "ı", with: "i")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
    static func numbers(_ spec: Any?) -> Set<Int> {
        if let a = spec as? [Int] { return Set(a) }
        guard let s = spec as? String else { return [] }
        var out = Set<Int>()
        for part in s.split(separator: ",") {
            let r = part.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if r.count == 2, r[0] <= r[1] { out.formUnion(r[0]...r[1]) } else if r.count == 1 { out.insert(r[0]) }
        }
        return out
    }
    static func optionCount(_ t: String) -> Int {
        t.split(separator: "\n").filter { $0.range(of: #"^\s*[A-Ea-e]\s*[\)\.\-]"#, options: .regularExpression) != nil }.count
    }

    static func main() {
        let args = CommandLine.arguments
        let fixture = args.count > 1 ? args[1] : "handoff/parser-beklenen.json"
        let files = NSHomeDirectory() + "/Library/Caches/CikmisCozucu/files/"
        guard let d = FileManager.default.contents(atPath: fixture),
              let list = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { print("TEST_ERROR fixture okunamadı"); exit(2) }
        var report = "# Ayrıştırıcı test sonucu (\(Date()))\n\n"
        var totalChecks = 0, totalPass = 0
        for e in list {
            let id = e["file_id"] as? String ?? "", name = e["name"] as? String ?? id
            let qs = QuestionParser.parse(url: URL(fileURLWithPath: files + id + ".pdf"))
            let byNum = Dictionary(qs.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
            let expCount = e["soru_sayisi"] as? Int ?? 0
            let expNums = numbers(e["soru_numaralari"])
            let gotNums = Set(qs.map(\.number))
            let missing = expNums.subtracting(gotNums).sorted(), extra = gotNums.subtracting(expNums).sorted()
            let key = e["cevap_anahtari"] as? [String: String] ?? [:]
            var keyOK = 0
            var keyBad: [String] = []
            for (k, v) in key {
                let got = byNum[Int(k) ?? -1]?.explanation.flatMap { ex -> String? in
                    ex.range(of: #"Cevap:\s*([A-E])"#, options: .regularExpression).map { String(ex[$0].last!) }
                }
                if got == v { keyOK += 1 } else { keyBad.append("\(k): beklenen \(v), bulunan \(got ?? "-")") }
            }
            var stemOK = 0, pageOK = 0, optOK = 0
            var sampleBad: [String] = []
            let samples = e["ornekler"] as? [[String: Any]] ?? []
            for s in samples {
                let no = s["no"] as? Int ?? -1
                guard let q = byNum[no] else { sampleBad.append("soru \(no): bulunamadı"); continue }
                let exp = norm(s["kok_baslangic"] as? String ?? "").split(separator: " ").prefix(4).joined(separator: " ")
                let gotStem = norm(q.text)
                if !exp.isEmpty && gotStem.contains(exp) { stemOK += 1 } else { sampleBad.append("soru \(no) kök: beklenen «\(exp)» bulunan «\(gotStem.prefix(80))»") }
                if let p = s["sayfa"] as? Int, p == q.page + 1 { pageOK += 1 } else { sampleBad.append("soru \(no) sayfa: beklenen \(s["sayfa"] ?? "-") bulunan \(q.page + 1)") }
                let oc = optionCount(q.text)
                if let so = s["sik_sayisi"] as? Int, so == oc { optOK += 1 } else { sampleBad.append("soru \(no) şık: beklenen \(s["sik_sayisi"] ?? "-") bulunan \(oc)") }
            }
            let countOK = qs.count == expCount
            totalChecks += 1 + key.count + samples.count * 3
            totalPass += (countOK ? 1 : 0) + keyOK + stemOK + pageOK + optOK
            let line = "\(e["modul"] ?? "") \(id.prefix(8)): sayı \(qs.count)/\(expCount)\(countOK ? " ✓" : " ✗") · eksik no \(missing.count) fazla no \(extra.count) · anahtar \(keyOK)/\(key.count) · örnek kök \(stemOK)/\(samples.count) sayfa \(pageOK)/\(samples.count) şık \(optOK)/\(samples.count)"
            print(line)
            report += "## \(name) (\(id))\n- \(line)\n"
            if !missing.isEmpty { report += "- Eksik numaralar: \(missing.map(String.init).joined(separator: ", "))\n" }
            if !extra.isEmpty { report += "- Fazla numaralar: \(extra.map(String.init).joined(separator: ", "))\n" }
            for b in keyBad.sorted().prefix(30) { report += "- Anahtar \(b)\n" }
            for b in sampleBad { report += "- \(b)\n" }
            report += "\n"
        }
        let pct = totalChecks == 0 ? 0 : 100 * totalPass / totalChecks
        print("TOPLAM \(totalPass)/\(totalChecks) (%\(pct))")
        try? report.write(toFile: (fixture as NSString).deletingLastPathComponent + "/parser-test-sonuc.md", atomically: true, encoding: .utf8)
    }
}
