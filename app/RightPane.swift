import SwiftUI
import PDFKit

// MARK: - PDF görüntüleyici

struct PDFKitView: NSViewRepresentable {
    let url: URL
    var goToPage: Int?
    var rect: CGRect?          // sorunun ilk satırı (sayfa koordinatı)
    /// Isı haritası: (sayfa 0 tabanlı, paragrafın ilk satırı, yoğunluk 0–1) → soru çıkmış paragraflar renklenir
    var heat: [AppState.HeatMark]?

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displaysPageBreaks = true
        v.backgroundColor = .windowBackgroundColor
        v.document = PDFDocument(url: url)
        context.coordinator.url = url
        if let h = heat, let doc = v.document { Self.applyHeat(h, to: doc) }
        return v
    }

    /// Soru çıkmış paragrafların ilk satırlarını turuncu tonla işaretler (koyu = çok soru)
    static func applyHeat(_ marks: [AppState.HeatMark], to doc: PDFDocument) {
        for m in marks {
            guard let page = doc.page(at: m.page), !m.firstLine.isEmpty else { continue }
            let found = doc.findString(m.firstLine, withOptions: [.caseInsensitive]).filter { $0.pages.contains(page) }
            guard let sel = found.first else { continue }
            for line in sel.selectionsByLine() {
                let a = PDFAnnotation(bounds: line.bounds(for: page).insetBy(dx: -2, dy: -1), forType: .highlight, withProperties: nil)
                a.color = NSColor.systemOrange.withAlphaComponent(0.18 + 0.5 * m.level)
                a.contents = "\(m.count) soru"
                page.addAnnotation(a)
            }
        }
    }

    func updateNSView(_ v: PDFView, context: Context) {
        if context.coordinator.url != url {
            v.document = PDFDocument(url: url)
            context.coordinator.url = url
            context.coordinator.lastJump = ""
            if let h = heat, let doc = v.document { Self.applyHeat(h, to: doc) }
        }
        guard let doc = v.document, let p = goToPage, let page = doc.page(at: p) else { return }
        let key = "\(p)|\(rect.map { "\($0)" } ?? "")"
        guard key != context.coordinator.lastJump else { return }
        context.coordinator.lastJump = key
        DispatchQueue.main.async {
            if let r = rect, r != .zero {
                // Sorunun biraz üstünden başlayacak şekilde kaydır ve ilk satırı vurgula
                v.go(to: CGRect(x: r.minX, y: r.maxY + 24, width: 1, height: 1), on: page)
                if let sel = page.selection(for: r.insetBy(dx: -2, dy: -2)) {
                    sel.color = NSColor.systemYellow.withAlphaComponent(0.55)
                    v.highlightedSelections = [sel]
                }
            } else {
                v.highlightedSelections = nil
                v.go(to: page)
            }
        }
    }

    final class Coordinator { var url: URL?; var lastJump = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

// MARK: - Çıkmış seçme alanı

struct ExamPicker: View {
    @EnvironmentObject var state: AppState
    var onOpen: (ExamFile) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(state.driveReady ? "ÇIKMIŞLAR" : "SORULAR") · \(state.notebookTitle)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if state.examsLoading { ProgressView().controlSize(.small) }
                else {
                    Button { state.loadExams(refresh: true) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Drive'ı yeniden tara")
                }
            }
            if state.years.isEmpty {
                Text(!state.driveReady ? "Soruları görmek için Drive'a giriş yapmanız gerekmektedir."
                     : state.examsLoading ? "Çıkmışlar Drive'dan taranıyor…"
                     : (state.examsError.map { "Çıkmışlar alınamadı: \($0)" } ?? "Bu modül için çıkmış bulunamadı."))
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(state.years, id: \.self) { y in
                            Button(y) { state.selectedYear = y }
                                .buttonStyle(.borderedProminent)
                                .tint(state.selectedYear == y ? .accentColor : .gray.opacity(0.35))
                                .controlSize(.small)
                        }
                    }
                }
                List(state.exams.filter { $0.year == (state.selectedYear ?? state.years.first) }) { f in
                    Button { onOpen(f) } label: {
                        Label(f.name, systemImage: "doc.richtext").lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
        }
        .padding(10)
    }
}

// MARK: - Sekme çubuğu

struct TabBar: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(state.tabs) { t in
                    let active = t.id == state.activeTabID
                    HStack(spacing: 6) {
                        Image(systemName: icon(t.kind)).font(.caption)
                        Text(t.title).lineLimit(1).font(.callout)
                        Button { state.close(t) } label: { Image(systemName: "xmark").font(.caption2.bold()) }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(active ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                    .onTapGesture { state.activeTabID = t.id }
                    .frame(maxWidth: 220)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
        }
    }
    func icon(_ k: TabKind) -> String {
        switch k {
        case .exam: return "doc.questionmark"
        case .note: return "book.closed"
        case .summary: return "text.alignleft"
        }
    }
}

// MARK: - Numara şeridi

struct QuestionStrip: View {
    @EnvironmentObject var state: AppState
    let examID: String
    let questions: [Question]
    var onSelect: (Question) -> Void

    @State private var pickedSection: String?

    /// Toplu çıkmışta yıl bölümleri (sırasıyla)
    var sections: [String] {
        var out: [String] = []
        for q in questions { if let s = q.section, out.last != s, !out.contains(s) { out.append(s) } }
        return out
    }
    var currentSection: String? {
        if let p = pickedSection, sections.contains(p) { return p }
        if let sel = state.selectedQuestion, let q = questions.first(where: { $0.index == sel }), let s = q.section { return s }
        return sections.first
    }
    var visible: [Question] {
        guard let cur = currentSection else { return questions }
        return questions.filter { $0.section == cur }
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Soru No").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.top, 8).padding(.bottom, 5)
            BatchButton(examID: examID).padding(.bottom, 5)
            if sections.count > 1 {
                Menu {
                    ForEach(sections, id: \.self) { s in
                        Button("\(s)  (\(questions.filter { $0.section == s }.count))") { pickedSection = s }
                    }
                } label: {
                    Text(currentSection ?? "").font(.system(size: 11, weight: .semibold)).lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 74)
                .padding(.bottom, 5)
                .help("Toplu çıkmışta yıl seç")
            }
            Divider()
            let repeats = state.repeatedIndices(examID)
            ScrollView {
                // Çift sütun: 1 2 / 3 4 …
                LazyVGrid(columns: [GridItem(.fixed(34), spacing: 4), GridItem(.fixed(34), spacing: 4)], spacing: 4) {
                    ForEach(visible) { q in
                        let selected = state.selectedQuestion == q.index
                        let solved = state.solvedNumbers[examID]?.contains(q.index) == true
                        let working = state.inflight["\(examID)_\(q.index)"] != nil
                        let repeated = repeats.contains(q.index)
                        Button { onSelect(q) } label: {
                            Text("\(q.number)")
                                .font(.system(size: 13, weight: selected ? .bold : .medium).monospacedDigit())
                                .minimumScaleFactor(0.6).lineLimit(1)
                                .frame(width: 34, height: 26)
                                .background {
                                    // Arka planda çözülüyor: zemin yavaşça "nefes alır"
                                    if working && !selected { BreathingFill() }
                                    else {
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(selected ? Color.accentColor : (solved ? Color.green.opacity(0.22) : Color.gray.opacity(0.12)))
                                    }
                                }
                                .foregroundStyle(selected ? .white : .primary)
                                .overlay(alignment: .topLeading) {
                                    if repeated { Circle().fill(Color.orange).frame(width: 5, height: 5).padding(3) }
                                }
                        }
                        .buttonStyle(.plain)
                        .help(working && !selected ? "Arka planda çözülüyor…" : String(q.text.prefix(120)))
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .frame(width: 84)
        .background(.bar)
    }

    /// "Dönem 3 Modül 2 2027 Komite Soruları" → "2027" gibi kısa etiket
    func shortSection(_ s: String) -> String {
        if let r = s.range(of: #"20\d{2}"#, options: .regularExpression) { return String(s[r]) }
        if let r = s.range(of: #"'\s?\d{2}"#, options: .regularExpression) { return "20" + s[r].filter(\.isNumber) }
        return String(s.prefix(10))
    }
}

// MARK: - Sağ panel

struct RightPane: View {
    @EnvironmentObject var state: AppState
    var onOpenExam: (ExamFile) -> Void
    var onSelectQuestion: (Question) -> Void

    var body: some View {
        HStack(spacing: 0) {
            if let t = state.activeTab, case .exam(let f) = t.kind {
                if let qs = state.questionsByTab[t.id] {
                    if qs.isEmpty {
                        Text("Soru\nbulunamadı").font(.system(size: 10)).multilineTextAlignment(.center)
                            .foregroundStyle(.secondary).frame(width: 84).frame(maxHeight: .infinity).background(.bar)
                    } else {
                        QuestionStrip(examID: f.id, questions: qs, onSelect: onSelectQuestion).id(f.id)
                    }
                } else {
                    ProgressView().controlSize(.small).frame(width: 84).frame(maxHeight: .infinity).background(.bar)
                }
                Divider()
            }
            SplitView(vertical: false, autosave: "RightSplit", panes: [
                .init(view: AnyView(ExamPicker(onOpen: onOpenExam).environmentObject(state)),
                      min: 90, initial: 180, holding: 260),
                .init(view: AnyView(VStack(spacing: 0) {
                    if !state.tabs.isEmpty { TabBar(); Divider() }
                    content
                }.environmentObject(state)),
                      min: 260, initial: nil, holding: 200),
            ])
        }
    }

    @ViewBuilder var content: some View {
        if let t = state.activeTab {
            switch t.kind {
            case .exam(let f):
                if let p = f.localPath {
                    let q = state.questionsByTab[t.id]?.first { $0.index == state.selectedQuestion }
                    PDFKitView(url: URL(fileURLWithPath: p), goToPage: q?.page, rect: q?.rect)
                } else {
                    VStack(spacing: 10) { ProgressView(); Text("İndiriliyor…").foregroundStyle(.secondary) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .note(_, let path):
                PDFKitView(url: URL(fileURLWithPath: path), goToPage: state.notePage[path], heat: state.noteHeat[path])
            case .summary(_, let md):
                MarkdownView(markdown: md.isEmpty ? state.summaryMarkdown : md,
                             placeholder: state.summaryLoading ? "Özet hazırlanıyor…" : "Özet yok")
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass").font(.system(size: 36)).foregroundStyle(.tertiary)
                Text(state.driveReady ? "Yukarıdan bir çıkmış seç" : "Giriş yaptıktan sonra yukarıdan bir soru dosyası seç").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// PDF'de vurgulanacak metin: sorunun ilk satırının başı
    func highlightKey(_ q: Question) -> String {
        let firstLine = q.text.split(separator: "\n").first.map(String.init) ?? q.text
        return String(firstLine.prefix(40))
    }
}

/// Tüm sınavı arka planda çöz / ilerleme ve durdur
struct BatchButton: View {
    @EnvironmentObject var state: AppState
    let examID: String
    var body: some View {
        if state.batchExam == examID {
            HStack(spacing: 3) {
                Text("\(state.batchDone)/\(state.batchTotal)").font(.system(size: 10, weight: .medium).monospacedDigit())
                Button { state.stopBatch() } label: { Image(systemName: "stop.fill").font(.system(size: 8)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Durdur: kuyruk boşalır, süren çözümler kesilir")
            }
        } else if case .exam(let f)? = state.activeTab?.kind, f.id == examID {
            Button { state.solveAll(f) } label: {
                Label("Hepsi", systemImage: "bolt.horizontal").font(.system(size: 10, weight: .medium))
            }
            .buttonStyle(.borderless).controlSize(.mini)
            .disabled(state.batchExam != nil)
            .help(state.batchExam != nil ? "Başka bir sınav çözülüyor" : "Bu sınavdaki çözülmemiş tüm soruları arka planda çöz (yalnızca ana model, aynı anda 2 soru)")
        }
    }
}

/// Arka planda çözülen soru: yumuşak nefes alan turuncu zemin + köşede yanıp sönen nokta
struct BreathingFill: View {
    @State private var on = false
    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color.orange.opacity(on ? 0.34 : 0.12))
            .overlay(alignment: .topTrailing) {
                Circle().fill(Color.orange)
                    .frame(width: 5, height: 5)
                    .opacity(on ? 1 : 0.35)
                    .padding(3)
            }
            .onAppear { withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { on = true } }
    }
}
