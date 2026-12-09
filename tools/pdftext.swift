import Foundation
import PDFKit
// pdftext <dosya.pdf>: PDF metnini sayfa sayfa stdout'a yazar
guard CommandLine.arguments.count > 1, let doc = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1])) else { exit(1) }
for i in 0..<doc.pageCount {
    // Sayfalar form feed (\f) ile ayrılır: indeksleme sayfa numarasını buradan bulur
    if let s = doc.page(at: i)?.string { print(s); print("\u{0C}") } else { print("\u{0C}") }
}
