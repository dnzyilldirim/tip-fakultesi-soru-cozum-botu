import SwiftUI

// MARK: - Çalışma ekranı (Anımsatıcılar/Notlar düzeninde): solda kenar çubuğu, sağda içerik.
// Kenar çubuğu: akıllı liste kutuları (Bugün, Tekrar, Soru çöz, Deneme) · Plan/Ağırlık/İstatistik · branşa göre dersler.

extension AppState {
    /// Kenar çubuğu seçimi: "c:<CalisTab>" ya da "l:<note_id>"
    var studySelection: String? {
        get { section == .ogren ? learnNote.map { "l:" + $0 } : "c:\(calisTab)" }
        set {
            guard let v = newValue else { return }
            if v.hasPrefix("l:") { learnNote = String(v.dropFirst(2)); section = .ogren }
            else if let t = Int(v.dropFirst(2)) { calisTab = t; section = .calis }
        }
    }

    /// "Farmakoloji s15,16-Aritmi Tedavisinde … - Prof. Dr. X" → "Aritmi Tedavisinde …"
    static func shortLesson(_ l: String) -> String {
        var s = l.replacingOccurrences(of: #"^[^\d]*?\s[sS]\s?[\d,\-sS ]+\)?\s*[-–:]?\s*"#, with: "", options: .regularExpression)
        if let r = s.range(of: #"\s[-–]\s?(Prof|Doç|Dr|Uzm|GRUP|Öğr|Arş).*$"#, options: .regularExpression) { s = String(s[..<r.lowerBound]) }
        s = s.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? l : s
    }

    func todayCount() -> Int {
        DB.shared.query("SELECT COUNT(*) AS n FROM plan WHERE donem = ? AND modul = ? AND day <= ? AND done = 0",
                        [donem, modul, Self.day(Date())]).first?["n"] as? Int ?? 0
    }

    func unsolvedCount() -> Int {
        DB.shared.query("SELECT COUNT(DISTINCT uq) AS n FROM solid WHERE donem = ? AND modul = ? AND qid NOT IN (SELECT qid FROM attempts)",
                        [donem, modul]).first?["n"] as? Int ?? 0
    }
}

struct StudyView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 0) {
            StudySidebar().frame(width: 260)
            Divider()
            Group {
                if state.section == .ogren, let n = state.learnNote { LessonPane(noteID: n) }
                else { CalisView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
            .animation(.easeOut(duration: 0.15), value: state.studySelection)
        }
    }
}

struct StudySidebar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let _ = (state.studyVersion, state.indexVersion)
        let lessons = state.lessonWeights()
        var total: [String: Int] = [:]
        for l in lessons { total[l.branch, default: 0] += l.count }
        let branches = total.keys.sorted { (total[$0] ?? 0, $1) > (total[$1] ?? 0, $0) }
        let due = state.cards(note: nil, dueOnly: true).count + state.dueQuestionIDs().count
        return VStack(spacing: 0) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                SmartTile(tab: .today, icon: "calendar", color: .blue, count: state.todayCount())
                SmartTile(tab: .review, icon: "arrow.clockwise", color: .orange, count: due)
                SmartTile(tab: .solve, icon: "checklist", color: .green, count: state.unsolvedCount())
                SmartTile(tab: .mock, icon: "timer", color: .purple, count: nil)
            }
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
            List(selection: Binding(get: { state.studySelection }, set: { state.studySelection = $0 })) {
                Section {
                    row(.plan, "list.bullet.rectangle")
                    row(.weight, "chart.bar.xaxis")
                    row(.stats, "chart.line.uptrend.xyaxis")
                }
                ForEach(branches, id: \.self) { b in
                    Section {
                        ForEach(lessons.filter { $0.branch == b }.sorted { AppState.session($0.lesson) < AppState.session($1.lesson) }) { l in
                            HStack(spacing: 6) {
                                Text(AppState.shortLesson(l.lesson)).lineLimit(1).help(l.lesson)
                                Spacer(minLength: 4)
                                if l.count > 0 {
                                    Text("\(l.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            .tag("l:" + l.id)
                        }
                    } header: {
                        HStack { Text(b); Spacer(); Text("\(total[b] ?? 0)").monospacedDigit() }
                    }
                }
            }
            .listStyle(.sidebar)
        }
        .background(.regularMaterial)
    }

    func row(_ t: CalisTab, _ icon: String) -> some View {
        Label(t.title, systemImage: icon).tag("c:\(t.rawValue)")
    }
}

/// Anımsatıcılar'daki akıllı liste kutusu
struct SmartTile: View {
    @EnvironmentObject var state: AppState
    let tab: CalisTab
    let icon: String
    let color: Color
    let count: Int?
    @State private var hover = false

    var body: some View {
        let on = state.section == .calis && state.calisTab == tab.rawValue
        Button { withAnimation(Theme.snappy) { state.calisTab = tab.rawValue; state.section = .calis } } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(on ? color : .white)
                        .frame(width: 24, height: 24).background(on ? Color.white : color, in: Circle())
                    Spacer()
                    if let c = count { Text("\(c)").font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(on ? .white : .primary) }
                }
                Text(tab.title).font(.callout.weight(.medium)).foregroundStyle(on ? .white : .secondary)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if on { Color.clear.glassSurface(12, tint: color, interactive: true) }
                else { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hover ? 0.09 : 0.05)) }
            }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(on ? 0 : 0.08), lineWidth: Theme.hairline))
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .scaleEffect(hover && !on ? 1.015 : 1)
            .animation(Theme.snappy, value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Seçili ders: başlık + alt sekmeler (yerel segmentli kontrol) + içerik
struct LessonPane: View {
    @EnvironmentObject var state: AppState
    let noteID: String

    var body: some View {
        let w = state.lessonWeights().first { $0.id == noteID }
        let name = w?.lesson ?? (DB.shared.query("SELECT lesson FROM chunks WHERE note_id = ? LIMIT 1", [noteID]).first?["lesson"] as? String ?? "")
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(AppState.shortLesson(name)).font(.title3.weight(.semibold)).lineLimit(1).help(name)
                    Text([w?.branch, w.map { "\($0.count) soru" + ($0.repeated > 0 ? " · \($0.repeated)'i birden çok yılda çıktı" : "") },
                          w.flatMap { $0.years.isEmpty ? nil : $0.years.joined(separator: ", ") }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let p = LessonProgress.load(state).first(where: { $0.id == noteID }) {
                    HStack(spacing: 6) {
                        ProgressView(value: p.total).frame(width: 60).controlSize(.mini)
                        Text("%\(Int(p.total * 100))").font(.caption.monospacedDigit().weight(.semibold))
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4).glassCapsule()
                    .help("Ders ilerlemesi · not \(p.readMin)/\(p.readTarget) dk" + (p.qAll > 0 ? " · soru \(p.qDone)/\(p.qAll)" : "")
                          + (p.cardsAll > 0 ? " · bilgi kartı \(p.cardsDone)/\(p.cardsAll)" : ""))
                }
                GlassTabBar(items: LearnTab.order.map { ($0.rawValue, $0.title) }, selection: $state.learnTab, compact: true)
                    .fixedSize()
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            Group {
                switch LearnTab(rawValue: state.learnTab) ?? .card {
                case .note: NoteReader(noteID: noteID, lesson: name)
                case .heat: HeatPane(noteID: noteID, lesson: name)
                case .card: LessonCardView(noteID: noteID, lesson: name)
                case .flash: FlashcardsView(noteID: noteID, lesson: name)
                case .quiz: QuizView(noteID: noteID, lesson: name)
                case .read: ReadAskView(noteID: noteID, lesson: name)
                case .links: LinksView(noteID: noteID)
                case .image: OcclusionEditor(noteID: noteID, lesson: name)
                }
            }
            .id("\(noteID)-\(state.learnTab)")
        }
        // Son işlemler: hangi derste hangi sekmede kalındı (giriş ekranı ve Çalışma'ya dönüş için)
        .onAppear { state.logLesson(noteID, lesson: name) }
        .onChange(of: state.learnTab) { _, _ in state.logLesson(noteID, lesson: name) }
    }
}

/// Çalış içerikleri için ortak başlık (Anımsatıcılar gibi büyük, sade)
struct PaneTitle<Trailing: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.title2.weight(.bold))
            if !subtitle.isEmpty { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            Spacer()
            trailing
        }
        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
    }
}


/// Ders notunu doğrudan okuma: PDF (soru çıkmış yerler işaretli) ya da düz metin; ◀ ▶ ile soru çıkan yerler arasında gezinme
struct NoteReader: View {
    @EnvironmentObject var state: AppState
    let noteID: String
    let lesson: String
    @State private var asText = false
    @State private var hotIdx = -1
    @State private var openQs: Int?
    @AppStorage("readerFontSize") private var fontSize = 15.0
    var body: some View {
        let name = DB.shared.query("SELECT note_name FROM chunks WHERE note_id = ? LIMIT 1", [noteID]).first?["note_name"] as? String ?? ""
        let isPDF = name.lowercased().hasSuffix(".pdf")
        let paras = state.paraHeat(noteID)
        // Soru çıkan yerler (metin sırasıyla); PDF'te sayfası bilinenler
        let hot = paras.enumerated().filter { $0.element.count > 0 && (!isPDF || asText || $0.element.page > 0) }.map(\.offset)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if isPDF {
                    GlassTabBar(items: [(false, "PDF"), (true, "Metin")], selection: $asText, compact: true)
                }
                if asText || !isPDF {
                    HStack(spacing: 8) {
                        Button { fontSize = max(11, fontSize - 1) } label: { Image(systemName: "textformat.size.smaller") }.buttonStyle(.borderless)
                        Text("\(Int(fontSize))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Button { fontSize = min(24, fontSize + 1) } label: { Image(systemName: "textformat.size.larger") }.buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5).glassCapsule()
                }
                Spacer()
                if !hot.isEmpty { HStack(spacing: 8) {
                    Button { jump(-1, hot, paras, isPDF) } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless)
                        .keyboardShortcut(.leftArrow, modifiers: .command).help("Önceki soru çıkan yer (⌘←)")
                    Text(hotIdx >= 0 ? "\(hotIdx + 1)/\(hot.count) soru çıkan yer" : "\(hot.count) soru çıkan yer")
                        .font(.caption.monospacedDigit()).foregroundStyle(.orange)
                    Button { jump(1, hot, paras, isPDF) } label: { Image(systemName: "chevron.right") }.buttonStyle(.borderless)
                        .keyboardShortcut(.rightArrow, modifiers: .command).help("Sonraki soru çıkan yer (⌘→)")
                }.padding(.horizontal, 10).padding(.vertical, 5).glassCapsule(tint: .orange.opacity(0.15)) }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            if isPDF && !asText {
                HeatPDF()
                    .onAppear { state.openNoteWithHeat(noteID, lesson: lesson, page: nil) }
                    .onChange(of: noteID) { _, n in state.openNoteWithHeat(n, lesson: lesson, page: nil); hotIdx = -1 }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(paras.enumerated()), id: \.offset) { i, p in
                                VStack(alignment: .leading, spacing: 4) {
                                    if p.page > 0 || p.count > 0 {
                                        HStack(spacing: 6) {
                                            if p.page > 0 { Text("s. \(p.page)").font(.caption2).foregroundStyle(.tertiary) }
                                            if p.count > 0 {
                                                // Tıklayınca bu paragrafa bağlanan çıkmış sorular
                                                Button { openQs = openQs == i ? nil : i } label: {
                                                    Text("\(p.count) soru").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                                                }.buttonStyle(.plain).help("Bu paragraftan çıkan soruları göster")
                                            }
                                        }
                                    }
                                    Text(p.text).font(.system(size: fontSize)).lineSpacing(3).textSelection(.enabled)
                                    if openQs == i {
                                        FlowChips(items: state.paraQuestions(p.qids)) { r in state.openRelated(r) }
                                    }
                                }
                                .padding(.leading, 8)
                                .overlay(alignment: .leading) { if p.count > 0 { Rectangle().fill(Color.orange.opacity(hot.firstIndex(of: i) == hotIdx ? 1 : 0.6)).frame(width: 3) } }
                                .id(i)
                            }
                        }
                        .padding(20).frame(maxWidth: 820, alignment: .leading)
                    }
                    .onChange(of: hotIdx) { _, k in
                        if k >= 0, k < hot.count { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(hot[k], anchor: .top) } }
                    }
                }
            }
        }
    }

    func jump(_ d: Int, _ hot: [Int], _ paras: [AppState.ParaHeat], _ isPDF: Bool) {
        guard !hot.isEmpty else { return }
        hotIdx = hotIdx < 0 ? (d > 0 ? 0 : hot.count - 1) : (hotIdx + d + hot.count) % hot.count
        if isPDF && !asText {
            let p = paras[hot[hotIdx]]
            state.openNoteWithHeat(noteID, lesson: lesson, page: p.page)
        }
    }
}
