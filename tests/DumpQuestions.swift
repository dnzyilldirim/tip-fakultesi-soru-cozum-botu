import Foundation
/// dumpq <çıktı.json> <pdf>... : ayrıştırılmış soruları JSON'a yazar (değerlendirme betikleri için; ekrana içerik basmaz)
@main
struct DumpQ {
    static func main() {
        let a = CommandLine.arguments
        var out: [String: [[String: Any]]] = [:]
        for p in a.dropFirst(2) {
            let id = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            out[id] = QuestionParser.parse(url: URL(fileURLWithPath: p)).map { ["number": $0.number, "text": $0.text] }
        }
        let d = try! JSONSerialization.data(withJSONObject: out)
        try! d.write(to: URL(fileURLWithPath: a[1]))
        print("dumped", out.count)
    }
}
