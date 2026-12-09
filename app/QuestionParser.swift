import Foundation
import PDFKit
import Vision

/// PDF'ten soruları numaralarına göre ayırır (bölümleme yok, PDF sırasıyla tek liste).
/// - Satırları konumlarına göre okur; iki sütunlu sayfalarda önce sol, sonra sağ sütun.
/// - Satır başında numara olan ve en az iki şık (A) B) …) içeren her blok bir sorudur.
/// - Şıksız numaralı bloklar: şıklardan önce geliyorsa sorunun parçası, sonra geliyorsa açıklamalı cevaptır.
enum QuestionParser {
    private static let qPattern = try! NSRegularExpression(pattern: #"^\s*(\d{1,3})\s*[\.\)\-]\s*(\S.*)?$"#)
    /// "Soru 12: …" biçimli çözüm/soru başlangıcı → "12. …"
    private static let soruPattern = try! NSRegularExpression(pattern: #"^\s*Soru\s+(\d{1,3})\s*[:\.\-]\s*(.*)$"#, options: [.caseInsensitive])
    /// Noktalamasız cevap anahtarı satırı: "1 E 26 D 51 A"
    private static let bareKeyLine = try! NSRegularExpression(pattern: #"^\s*(?:\d{1,3}\s*[\.\)\-]?\s+[A-Ea-e]\s*){2,}$"#)
    private static let bareKeyPair = try! NSRegularExpression(pattern: #"(\d{1,3})\s*[\.\)\-]?\s+([A-Ea-e])(?=\s|$)"#)
    private static let optPattern = try! NSRegularExpression(pattern: #"(?:^|\s)[A-Ea-e]\s?[\)\.](?:\s|$)"#)

    struct Line { let text: String; let rect: CGRect }

    /// Sayfadaki satırları okuma sırasına koyar
    static func orderedLines(_ page: PDFPage) -> [Line] {
        let box = page.bounds(for: .mediaBox)
        var lines: [Line] = (page.selection(for: box)?.selectionsByLine() ?? []).compactMap { s in
            guard let t = s.string?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return Line(text: t, rect: s.bounds(for: page))
        }
        // Metin katmanı yoksa ya da çok azsa (taranmış / karma sayfa: yalnızca başlık metni) yazı tanıma ile oku
        let chars = lines.reduce(0) { $0 + $1.text.count }
        if chars < 40 || brokenText(lines.map(\.text).joined(separator: " ")) { let o = ocrLines(page); if !o.isEmpty { lines = o } }
        else if chars < 250 {
            let o = ocrLines(page)
            if o.reduce(0, { $0 + $1.text.count }) > chars * 3 { lines = o }
        }
        let mid = box.midX
        let left = lines.filter { $0.rect.maxX <= mid + 8 }
        let right = lines.filter { $0.rect.minX >= mid - 8 }
        let twoCol = left.count >= 5 && right.count >= 5 &&
            Double(left.count + right.count) / Double(max(lines.count, 1)) > 0.75
        let byY: (Line, Line) -> Bool = { $0.rect.maxY > $1.rect.maxY }
        guard twoCol else { return lines.sorted(by: byY) }

        let spanning = lines.filter { $0.rect.maxX > mid + 8 && $0.rect.minX < mid - 8 }
        let topCol = (left + right).map(\.rect.maxY).max() ?? 0
        let header = spanning.filter { $0.rect.minY >= topCol - 2 }.sorted(by: byY)
        let footer = spanning.filter { $0.rect.minY < topCol - 2 }.sorted(by: byY)
        return header + left.sorted(by: byY) + right.sorted(by: byY) + footer
    }

    private static func optionCount(_ lines: [String]) -> Int {
        lines.reduce(0) { n, l in
            let ns = l as NSString
            return n + optPattern.numberOfMatches(in: l, range: NSRange(location: 0, length: ns.length))
        }
    }

    static func parse(url: URL) -> [Question] {
        guard let doc = PDFDocument(url: url) else { return [] }

        struct Block { var num: Int; var page: Int; var rect: CGRect; var lines: [String]; var set: String? = nil }
        var blocks: [Block] = []
        // Set başlığı için son numarasız satırlar (ör. "2026 FİNAL SORULARI")
        var recent: [String] = []
        let yearRe = try! NSRegularExpression(pattern: #"(20[0-3]\d)(?:\s*[-–/]\s*(20[0-3]\d))?"#)
        func yearLabel(_ lines: [String]) -> String? {
            for l in lines.reversed() where l.count < 90 && !l.contains("?") && !l.hasPrefix("(") {
                let ns = l as NSString
                guard let m = yearRe.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) else { continue }
                return ns.substring(with: m.range)
                    .replacingOccurrences(of: " ", with: "")
            }
            return nil
        }

        // 1) Numaralı satırlarda blok aç
        var seqIndex = -1   // sıralı ilerleyen (+1…+3) son bloğun yeri
        var bareKeys: [Int: String] = [:]   // noktalamasız tablo cevap anahtarı (tek setli PDF'lerde kullanılır)
        func addBlock(_ n: Int, _ pi: Int, _ ln: Line, _ rest: String) {
            // Yeni set başlangıcında (numara 1–2) yakın başlıktan yılı al; yoksa önceki seti sürdür
            let set = n <= 2 ? (yearLabel(recent) ?? blocks.last?.set) : blocks.last?.set
            blocks.append(Block(num: n, page: pi, rect: ln.rect, lines: rest.isEmpty ? [] : [rest], set: set))
            seqIndex = blocks.count - 1
            recent = []
        }
        for pi in 0..<doc.pageCount {
            guard let page = doc.page(at: pi) else { continue }
            for var ln in orderedLines(page) {
                var ns = ln.text as NSString
                let full = NSRange(location: 0, length: ns.length)
                if bareKeyLine.firstMatch(in: ln.text, range: full) != nil {
                    for m in bareKeyPair.matches(in: ln.text, range: full) {
                        if let n = Int(ns.substring(with: m.range(at: 1))), bareKeys[n] == nil {
                            bareKeys[n] = ns.substring(with: m.range(at: 2)).uppercased()
                        }
                    }
                    continue
                }
                if let m = soruPattern.firstMatch(in: ln.text, range: full) {
                    ln = Line(text: ns.substring(with: m.range(at: 1)) + ". " + ns.substring(with: m.range(at: 2)), rect: ln.rect)
                    ns = ln.text as NSString
                }
                guard let m = qPattern.firstMatch(in: ln.text, range: NSRange(location: 0, length: ns.length)),
                      let n = Int(ns.substring(with: m.range(at: 1))), n > 0 else {
                    if !blocks.isEmpty { blocks[blocks.count - 1].lines.append(ln.text) }
                    recent.append(ln.text); if recent.count > 25 { recent.removeFirst() }
                    continue
                }
                let rest = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ""
                guard let last = blocks.last else { addBlock(n, pi, ln, rest); continue }
                let seq = seqIndex >= 0 ? blocks[seqIndex].num : 0
                if n > last.num && n <= last.num + 3 {
                    addBlock(n, pi, ln, rest)                                   // sıradaki numara
                } else if seqIndex < blocks.count - 1 && n > seq && n <= seq + 3 {
                    // Aradaki büyük atlama sahteymiş ("(2023-\n45. x2"): geri birleştir
                    for b in blocks[(seqIndex + 1)...] {
                        blocks[seqIndex].lines.append("\(b.num). " + b.lines.joined(separator: "\n"))
                    }
                    blocks.removeSubrange((seqIndex + 1)...)
                    addBlock(n, pi, ln, rest)
                } else if n > last.num {
                    blocks.append(Block(num: n, page: pi, rect: ln.rect, lines: rest.isEmpty ? [] : [rest]))  // atlama (doğrulanmadı)
                } else if n <= 2 && optionCount(last.lines) >= 2 {
                    addBlock(n, pi, ln, rest)                                   // yeni set / açıklamalar
                } else if n == last.num && optionCount(last.lines) >= 2 && rest.count > 15 {
                    addBlock(n, pi, ln, rest)                                   // aynı numara tekrar basılmış (ör. iki tane "8.")
                } else {
                    blocks[blocks.count - 1].lines.append(ln.text)              // metin içi sayı / öncül
                }
            }
        }

        // 2) Numara 1'e döndüğü yerlerden parçalara böl (toplu çıkmış setleri / sondaki açıklamalar)
        var runs: [[Block]] = []
        var maxSeen = 0
        for b in blocks {
            // Önceki blok henüz şıklarını almadıysa (öncül listesi: "1. ... 2. ...") yeni parça açma
            let prevHasOptions = runs.last?.last.map { optionCount($0.lines) >= 2 } ?? true
            if runs.isEmpty || (b.num <= 2 && maxSeen >= 10 && prevHasOptions) { runs.append([]); maxSeen = 0 }
            runs[runs.count - 1].append(b)
            maxSeen = max(maxSeen, b.num)
        }

        // 3) Parçanın çoğunluğu şıksızsa açıklama parçasıdır; değilse soru parçası
        var questions: [Block] = []
        var explanations: [Int: String] = [:]
        var lastQuestionRunStart = 0
        // Soru gibi görünen blok: en az bir şık ya da soru işareti içerir
        func looksLikeQuestion(_ b: Block) -> Bool {
            // Çözüm/cevap anahtarı parçaları soru değildir
            // (yalnızca ilk şıktan önce: son sorunun arkasına eklenen çözüm sayfaları soruyu düşürmesin)
            let firstOpt = b.lines.firstIndex { optionCount([$0]) > 0 } ?? b.lines.count
            if b.lines[..<firstOpt].contains(where: { $0.range(of: #"Cevap\s*:|Çözümü|Doğru cevap|Açıklama\s*:"#,
                                                    options: [.regularExpression, .caseInsensitive]) != nil }) { return false }
            return optionCount(b.lines) >= 1 || b.lines.prefix(6).contains { $0.contains("?") }
        }
        func merge(_ b: Block) {
            questions[questions.count - 1].lines.append("\(b.num). " + b.lines.joined(separator: "\n"))
        }

        for run in runs {
            let qLike = run.filter(looksLikeQuestion).count
            // Büyük bir soru setinden sonra gelen birkaç bloklük parça = çözüm sayfası artığı
            let tinyTail = !questions.isEmpty && run.count < 5 && questions.count - lastQuestionRunStart >= 20
            let isExplanation = !questions.isEmpty && (Double(qLike) / Double(run.count) < 0.5 || tinyTail)
            if isExplanation {
                let keyPat = try! NSRegularExpression(pattern: #"(?:^|\s)(\d{1,3})\s?[\.\)\-]\s*([A-Ea-e])(?=\s|$)"#)
                for b in run {
                    let body = b.lines.joined(separator: "\n")
                    let full = "\(b.num). " + body as NSString
                    let pairs = keyPat.matches(in: full as String, range: NSRange(location: 0, length: full.length))
                    if pairs.count >= 2 && full.length < 40 * pairs.count {
                        // Tablo biçimli cevap anahtarı: "1. C  21. B  41. B"
                        for m in pairs {
                            if let n = Int(full.substring(with: m.range(at: 1))),
                               explanations[lastQuestionRunStart * 1000 + n] == nil {
                                explanations[lastQuestionRunStart * 1000 + n] = "Cevap: " + full.substring(with: m.range(at: 2)).uppercased()
                            }
                        }
                    } else if pairs.count == 1 && full.length < 14 {
                        // Tek hücreye düşmüş tablo satırı: "70. C"
                        let m = pairs[0]
                        if let n = Int(full.substring(with: m.range(at: 1))), explanations[lastQuestionRunStart * 1000 + n] == nil {
                            explanations[lastQuestionRunStart * 1000 + n] = "Cevap: " + full.substring(with: m.range(at: 2)).uppercased()
                        }
                    } else if explanations[lastQuestionRunStart * 1000 + b.num] == nil {
                        explanations[lastQuestionRunStart * 1000 + b.num] = body
                    }
                }
                continue
            }
            lastQuestionRunStart = questions.count
            for b in run {
                let inRun = questions.count > lastQuestionRunStart
                guard inRun, let last = questions.last else {
                    if looksLikeQuestion(b) { questions.append(b) }
                    continue
                }
                let isNext = b.num > last.num && b.num <= last.num + 3
                let lastHasOptions = optionCount(last.lines) >= 2
                if isNext && looksLikeQuestion(b) {
                    questions.append(b)                       // sıradaki soru
                } else if !lastHasOptions {
                    merge(b)                                  // önceki sorunun numaralı öncülü
                } else if b.num >= last.num && looksLikeQuestion(b) {
                    questions.append(b)                       // numara atlamış / tekrar basılmış soru
                } else {
                    merge(b)
                }
            }
        }
        // Açıklamaları soru parçasındaki numarayla eşle
        var runStartOf: [Int] = []
        var start = 0
        for (i, q) in questions.enumerated() {
            if i > 0 && q.num <= 2 && questions[i - 1].num >= 10 { start = i }
            runStartOf.append(start)
        }

        // Birden çok soru seti varsa (toplu çıkmış) yıl bölümleri; tek sette bölüm yok
        let setStarts = runStartOf.enumerated().filter { $0.offset == 0 || $0.element != runStartOf[$0.offset - 1] }.count
        var sectionOf: [String?] = Array(repeating: nil, count: questions.count)
        if setStarts > 1 {
            var runSize: [Int: Int] = [:]
            for r in runStartOf { runSize[r, default: 0] += 1 }
            var labelOfRun: [Int: String] = [:]
            var used: [String: Int] = [:]
            var lastLabel: String?
            var unnamed = 0
            for (i, q) in questions.enumerated() where labelOfRun[runStartOf[i]] == nil {
                let r = runStartOf[i]
                // Başlıksız küçük artık parça (<10 soru) önceki bölüme katılır
                if q.set == nil && (runSize[r] ?? 0) < 10, let prev = lastLabel { labelOfRun[r] = prev; continue }
                var base: String
                if let y = q.set { base = y } else { unnamed += 1; base = "Bölüm \(unnamed)" }
                used[base, default: 0] += 1
                let label = used[base]! > 1 ? "\(base) (\(used[base]!))" : base
                labelOfRun[r] = label
                lastLabel = label
            }
            sectionOf = runStartOf.map { labelOfRun[$0] }
        }

        let singleSet = setStarts <= 1
        let inBody = try! NSRegularExpression(pattern: #"(?i)(?:do[ğg]ru\s+)?cevap\s*[:\-]?\s*\(?([A-E])\b"#)
        return questions.enumerated().map { i, q in
            var ex = explanations[runStartOf[i] * 1000 + q.num]
            if ex == nil, singleSet, let k = bareKeys[q.num] { ex = "Cevap: " + k }
            // Açıklamalı cevapta harf metnin içindeyse ("90-CEVAP A", "Doğru cevap: C") başa "Cevap: X" ekle
            if let e = ex, !e.hasPrefix("Cevap:") {
                let ns = e as NSString
                if let m = inBody.firstMatch(in: e, range: NSRange(location: 0, length: ns.length)) {
                    ex = "Cevap: " + ns.substring(with: m.range(at: 1)).uppercased() + "\n" + e
                } else if let k = singleSet ? bareKeys[q.num] : nil {
                    ex = "Cevap: " + k + "\n" + e
                }
            }
            return Question(index: i, number: q.num, section: sectionOf[i],
                            text: q.lines.joined(separator: "\n"),
                            page: q.page, rect: q.rect, explanation: ex)
        }
    }

    /// Taranmış sayfayı yazı tanıma (Türkçe) ile satırlara çevirir; konumlar PDF sayfa koordinatında
    static func ocrLines(_ page: PDFPage) -> [Line] {
        let box = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2.5
        let img = page.thumbnail(of: CGSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["tr-TR", "en-US"]
        req.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: cg).perform([req])
        return (req.results ?? []).compactMap { obs in
            guard let t = obs.topCandidates(1).first?.string else { return nil }
            let b = obs.boundingBox   // 0-1 arası, sol alt köken (PDF ile aynı yön)
            return Line(text: t, rect: CGRect(x: box.minX + b.minX * box.width, y: box.minY + b.minY * box.height,
                                              width: b.width * box.width, height: b.height * box.height))
        }
    }

    /// Bozuk metin katmanı: kopuk harfler ("f zyoloj ") ya da "sssss" tekrarları
    static func brokenText(_ t: String) -> Bool {
        let words = t.split { !$0.isLetter }
        guard words.count >= 30 else { return false }
        let short = words.filter { $0.count <= 2 }.count
        let repeats = (try? NSRegularExpression(pattern: #"(\p{L})\1{4,}"#))?.numberOfMatches(in: t, range: NSRange(location: 0, length: (t as NSString).length)) ?? 0
        return Double(short) / Double(words.count) > 0.4 || repeats > 3
    }

    static func isScanned(url: URL) -> Bool {
        guard let doc = PDFDocument(url: url) else { return false }
        let sample = (0..<min(3, doc.pageCount)).compactMap { doc.page(at: $0)?.string }.joined()
        return sample.trimmingCharacters(in: .whitespacesAndNewlines).count < 50
    }
}
