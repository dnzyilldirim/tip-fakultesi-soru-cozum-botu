import Foundation
import PDFKit
import Vision
// pdftext <dosya.pdf>: PDF metnini sayfa sayfa stdout'a yazar. Sayfalar form feed (\f) ile ayrılır.
// Metin katmanı yoksa ya da bozuksa ("f zyoloj" gibi kopuk harfler, "sssss" tekrarları) sayfa yazı tanımayla okunur.
guard CommandLine.arguments.count > 1, let doc = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1])) else { exit(1) }

func broken(_ t: String) -> Bool {
    // Görsel slayt PDF'i: metin katmanı birkaç harfin tekrarından ibaret (ör. 15 sayfada 50 tekil karakter)
    let letters = t.filter { $0.isLetter }
    if !letters.isEmpty && Set(letters.lowercased()).count < 12 { return true }
    let words = t.split { !$0.isLetter }.map(String.init)
    // Sayfada yalnızca başlık/altbilgi satırı varsa (görsel slayt) yazı tanıma denenir; daha uzun metin çıkarsa o alınır
    if words.count < 30 { return t.trimmingCharacters(in: .whitespacesAndNewlines).count < 200 }
    let short = words.filter { $0.count <= 2 }.count
    let repeats = (try? NSRegularExpression(pattern: #"(\p{L})\1{4,}"#))?.numberOfMatches(in: t, range: NSRange(location: 0, length: (t as NSString).length)) ?? 0
    return Double(short) / Double(words.count) > 0.4 || repeats > 3
}

func ocr(_ page: PDFPage) -> String {
    let box = page.bounds(for: .mediaBox)
    let img = page.thumbnail(of: CGSize(width: box.width * 2.5, height: box.height * 2.5), for: .mediaBox)
    guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.recognitionLanguages = ["tr-TR", "en-US"]
    req.usesLanguageCorrection = true
    try? VNImageRequestHandler(cgImage: cg).perform([req])
    return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
}

for i in 0..<doc.pageCount {
    guard let page = doc.page(at: i) else { print("\u{0C}"); continue }
    var s = page.string ?? ""
    if broken(s) { let o = ocr(page); if o.count > (s.count < 200 ? s.count : s.count / 2) { s = o } }
    // Wingdings/Symbol madde işaretleri (özel kullanım alanı) → •
    s = String(String.UnicodeScalarView(s.unicodeScalars.map { (0xE000...0xF8FF).contains($0.value) ? "•" : $0 }))
    print(s); print("\u{0C}")
}
