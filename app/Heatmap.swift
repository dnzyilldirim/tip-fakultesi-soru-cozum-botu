import SwiftUI

/// Öğren → Isı haritası: seçili dersin paragrafları (soru sayısıyla) + sağda işaretli not
struct HeatPane: View {
    @EnvironmentObject var state: AppState
    let noteID: String
    let lesson: String
    @State private var onlyHot = true
    var body: some View {
        SplitView(vertical: true, autosave: "HeatSplit", panes: [
            .init(view: AnyView(ParagraphList(noteID: noteID, lesson: lesson, onlyHot: $onlyHot).environmentObject(state)), min: 300, initial: nil, holding: 200),
            .init(view: AnyView(HeatPDF().environmentObject(state)), min: 300, initial: 520, holding: 240),
        ])
        .onChange(of: noteID) { _, _ in state.heatPDF = nil }
    }
}

struct ParagraphList: View {
    @EnvironmentObject var state: AppState
    let noteID: String
    let lesson: String
    @Binding var onlyHot: Bool
    @State private var expanded: Int?
    @State private var help = false

    var body: some View {
        let paras = state.paraHeat(noteID)
        let maxN = max(1, paras.map(\.count).max() ?? 1)
        let shown = onlyHot ? paras.filter { $0.count > 0 }.sorted { $0.count > $1.count } : paras
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lesson).font(.headline).lineLimit(1)
                Spacer()
                Picker("", selection: $onlyHot) {
                    Text("Soru çıkanlar").tag(true)
                    Text("Tüm not").tag(false)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 200).controlSize(.small)
                Button { help.toggle() } label: { Image(systemName: "questionmark.circle") }.buttonStyle(.plain)
                    .popover(isPresented: $help) {
                        Text("Sayı: bu paragrafa bağlanan farklı modül sınavı sorusu (aynı soru farklı yıllarda bir kez; final/büt sayılmaz; yalnızca güvenilir eşlemeler). Renk koyulaştıkça çok soru. Paragrafa tıkla: soruları görürsün, not sağda o sayfada işaretli açılır.")
                            .font(.callout).frame(width: 320).padding(12)
                    }
                Button { state.openNoteWithHeat(noteID, lesson: lesson, page: nil) } label: { Label("Notta göster", systemImage: "doc.richtext") }
                    .controlSize(.small).help("Ders notunu soru çıkmış paragraflar işaretli olarak aç")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(shown) { p in
                        Button {
                            state.openNoteWithHeat(noteID, lesson: lesson, page: p.page > 0 ? p.page : nil)
                            expanded = expanded == p.id ? nil : p.id
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text(p.count > 0 ? "\(p.count)" : "")
                                    .font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.white)
                                    .frame(width: 26, height: 20)
                                    .background(p.count > 0 ? heat(Double(p.count) / Double(maxN)) : Color.gray.opacity(0.15),
                                                in: RoundedRectangle(cornerRadius: 4))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.text.replacingOccurrences(of: "\n", with: " ").prefix(220))
                                        .font(.caption).foregroundStyle(p.count > 0 ? .primary : .secondary)
                                        .lineLimit(3).multilineTextAlignment(.leading)
                                    HStack(spacing: 8) {
                                        if p.page > 0 { Text("s. \(p.page)") }
                                        if !p.years.isEmpty { Text(p.years) }
                                    }.font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(6)
                            .background(p.count > 0 ? heat(Double(p.count) / Double(maxN)).opacity(0.08) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if expanded == p.id && p.count > 0 {
                            let qs = state.paraQuestions(p.qids)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Bu paragrafa bağlanan \(qs.count) soru (çözmek için tıkla):").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                FlowChips(items: qs) { r in state.openRelated(r) }
                            }
                            .padding(.leading, 40).padding(.bottom, 4)
                        }
                    }
                }
                .padding(10)
            }
        }
    }
}

/// Isı haritasının ne olduğunu anlatan üst bilgi
/// Isı haritası sekmesinin sağı: işaretli ders notu
struct HeatPDF: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if let p = state.heatPDF {
            PDFKitView(url: URL(fileURLWithPath: p), goToPage: state.notePage[p], heat: state.noteHeat[p]).id(p)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.richtext").font(.system(size: 30)).foregroundStyle(.tertiary)
                Text("Bir paragrafa ya da \"Notta göster\"e tıkla:\nders notu soru çıkmış yerler işaretli açılır.")
                    .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Soru etiketleri (yıl · soru), satır satır sarılır
struct FlowChips: View {
    let items: [AppState.Related]
    let onTap: (AppState.Related) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 4, alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(items) { r in
                Button { onTap(r) } label: {
                    Text("\(r.examYear) · \(r.examName.replacingOccurrences(of: ".pdf", with: "").prefix(18)) · \(r.label)")
                        .font(.caption2).lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }.buttonStyle(.plain).help(r.examName)
            }
        }
    }
}

/// 0–1 yoğunluk → sarıdan koyu turuncuya
func heat(_ x: Double) -> Color {
    Color(hue: 0.11 - 0.09 * min(1, max(0, x)), saturation: 0.85, brightness: 0.95 - 0.2 * min(1, max(0, x)))
}
