import SwiftUI

@main
struct CikmisCozucuApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        // Tek ana pencere: her açılışta kesin görünür (WindowGroup bazen pencere açmadan başlıyordu)
        Window("Tıp Fakültesi Soru Çözüm Botu", id: "main") {
            ZStack {
                ContentView()
                if state.showWelcome {
                    WelcomeView().transition(.opacity)
                }
            }
            .environmentObject(state)
            .frame(minWidth: 1100, minHeight: 680)
            .sheet(item: Binding(get: { state.pickingRootFor.map { PickTarget(id: $0) } },
                                 set: { state.pickingRootFor = $0?.id })) { t in
                DriveFolderPicker(donem: t.id).environmentObject(state)
            }
        }
        .defaultSize(width: 1500, height: 920)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Giriş Ekranını Göster") { withAnimation { state.showWelcome = true } }
                    .keyboardShortcut("0", modifiers: [.command, .shift])
            }
        }
        Settings {
            SettingsView().environmentObject(state)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var started = false

    var body: some View {
        VStack(spacing: 0) {
            SectionBar()
            Divider()
            switch state.section {
            case .cozum: solveUI
            case .harita: HeatmapView()
            case .calisma: PracticeView()
            case .plan: PlanView()
            case .ders: LearnView()
            }
        }
        .onAppear {
            guard !started else { return }
            started = true
            if UserDefaults.standard.object(forKey: "openToday") as? Bool ?? true, state.hasTodayPlan() {
                UserDefaults.standard.set(0, forKey: "planTab"); state.section = .plan
            }
            // Test için: open --args -startSection ders (argüman alanı kalıcı değildir)
            if let s = UserDefaults.standard.string(forKey: "startSection"), let sec = AppSection(rawValue: s) { state.section = sec }
            state.checkConnections()
            state.loadExams()
        }
    }

    /// Çözüm arayüzü (değişmeden)
    var solveUI: some View {
        SplitView(vertical: true, autosave: "MainSplit", panes: [
            .init(view: AnyView(Sidebar().environmentObject(state)),
                  min: 200, initial: 236, holding: 260),
            .init(view: AnyView(SolutionPane().environmentObject(state)),
                  min: 380, initial: nil, holding: 200),
            .init(view: AnyView(RightPane(onOpenExam: { state.openExam($0) },
                                          onSelectQuestion: selectQuestion).environmentObject(state)),
                  min: 340, initial: 600, holding: 240),
        ])
    }

    func selectQuestion(_ q: Question) {
        guard let t = state.activeTab, case .exam(let f) = t.kind else { return }
        state.select(q, in: f)
    }
}

/// Üst sekme çubuğu: Çözüm · Isı haritası · Çalışma planı · Ders öğrenme (+ modül bilgisi)
struct SectionBar: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppSection.allCases) { s in
                Button { state.section = s } label: {
                    Label(s.title, systemImage: s.icon).font(.callout.weight(state.section == s ? .semibold : .regular))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(state.section == s ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if state.section != .cozum {
                Text("Dönem \(state.donem) · Modül \(state.modul)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.bar)
    }
}

struct SolutionPane: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(state.selectedLabel ?? "Çözüm").font(.headline).lineLimit(1)
                if state.solving { ProgressView().controlSize(.small) }
                Text(state.solutionStatus).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if state.selectedQuestion != nil && !state.solving {
                    Button { reSolve() } label: { Label("Yeniden çöz", systemImage: "arrow.clockwise") }
                        .controlSize(.small)
                        .help("Seçili modla yeniden çöz")
                }
                Text(state.mode.title).font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if !state.missingLogins.isEmpty { LoginBanner() }
            if let t = state.trust() { TrustBar(t: t) }
            RelatedStrip()
            // Üst: çözüm · Alt: sohbet (aradaki çizgi sürüklenerek yükseklik ayarlanır)
            SplitView(vertical: false, autosave: "SolutionSplit", panes: [
                .init(view: AnyView(SolutionBody().environmentObject(state)), min: 160, initial: nil, holding: 200),
                .init(view: AnyView(ChatPane().environmentObject(state)), min: 110, initial: 260, holding: 250),
            ])
        }
    }

    func reSolve() {
        guard let t = state.activeTab, case .exam(let f) = t.kind,
              let q = state.questionsByTab[t.id]?.first(where: { $0.index == state.selectedQuestion }) else { return }
        state.select(q, in: f, reSolve: true)
    }
}

/// Çözümün üstündeki güven şeridi: etiket, anahtar çelişkisi, not yılı farkı, kaynak alıntısı, "yanlış" düğmesi
struct TrustBar: View {
    @EnvironmentObject var state: AppState
    let t: AppState.Trust
    @State private var asking = false
    @State private var reason = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                chip
                if let k = t.key {
                    Text(t.answer.map { "Anahtar \(k) · Çözüm \($0)" } ?? "Anahtar \(k)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                if t.label == .notInNote, let l = t.lesson, t.noteID == nil {
                    Text("Başka modül: \(l)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let ny = t.noteYear, let qy = t.questionYear, ny != qy {
                    Label("Soru \(qy), not \(ny)", systemImage: "calendar.badge.exclamationmark")
                        .font(.caption).foregroundStyle(abs(ny - qy) >= 2 ? .orange : .secondary)
                        .help("Soru ile kullanılan ders notu farklı yıllara ait; ders içeriği ya da hoca değişmiş olabilir")
                }
                Spacer()
                if t.label == .conflict {
                    Button { state.reSolveChecked() } label: { Label("Güçlü modelle kontrol et", systemImage: "checkmark.shield") }
                        .controlSize(.small)
                        .help("Görev modelleri > Anahtarla çelişen sorular modeliyle (varsayılan Orchestrator) yeniden çözer")
                }
                Button { asking = true } label: { Label("Bu çözüm yanlış", systemImage: "hand.thumbsdown") }
                    .controlSize(.small)
                    .popover(isPresented: $asking, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Neden yanlış? (isteğe bağlı)").font(.callout.weight(.medium))
                            TextField("ör. doğru cevap C, notta s. 12'de geçiyor", text: $reason, axis: .vertical)
                                .lineLimit(2...4).frame(width: 300)
                            HStack {
                                Spacer()
                                Button("Vazgeç") { asking = false }
                                Button("Kaydet ve yeniden çöz") {
                                    asking = false
                                    state.reSolveChecked(feedback: reason.trimmingCharacters(in: .whitespacesAndNewlines))
                                    reason = ""
                                }.keyboardShortcut(.defaultAction)
                            }
                        }.padding(12)
                    }
            }
            if let q = t.quote {
                Button { state.openSource(t) } label: {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "quote.opening").font(.caption2).foregroundStyle(.secondary)
                        Text(q).font(.caption).foregroundStyle(.primary).multilineTextAlignment(.leading).lineLimit(3)
                        Spacer(minLength: 4)
                        Text([t.lesson.map { String($0.prefix(40)) }, t.page.map { "s. \($0)" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Ders notunu bu sayfada aç")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(color.opacity(0.07))
        .overlay(alignment: .bottom) { Divider() }
    }

    var color: Color {
        switch t.label { case .verified: return .green; case .notInNote: return .gray; case .conflict: return .orange; case .unknown: return .clear }
    }

    @ViewBuilder var chip: some View {
        switch t.label {
        case .verified: Label("Notla doğrulandı", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .notInNote: Label("Notta yok", systemImage: "questionmark.folder").foregroundStyle(.secondary)
        case .conflict: Label("Anahtarla çelişiyor", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .unknown: Label("İndekslenmemiş", systemImage: "circle.dashed").foregroundStyle(.secondary)
        }
    }
}

/// Seçili sorunun diğer yıllardaki tekrarları ve benzerleri (madde 15–16)
struct RelatedStrip: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let _ = state.indexVersion
        let rel = state.related()
        let fq = state.frequency()
        if !rel.isEmpty || fq != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let f = fq {
                        let share = f.moduleCount > 0 ? Int((Double(f.lessonCount) / Double(f.moduleCount) * 100).rounded()) : 0
                        Label("Bu dersten \(f.lessonCount) soru (modülün %\(share)'i)\(f.years.isEmpty ? "" : " · \(f.years)") · bu paragraftan \(f.paraCount)\(f.repeats > 0 ? " · bu soru \(f.repeats) sınavda daha çıktı" : "")",
                              systemImage: "chart.bar.fill")
                            .font(.caption).foregroundStyle(.secondary)
                            .help("Modülün 2018 sonrası çıkmışları ders notlarına otomatik eşlendi (kelime benzerliği). Aynı soru farklı yıllarda bir kez sayılır.")
                        if !rel.isEmpty { Divider().frame(height: 14) }
                    }
                    let same = rel.filter { $0.kind == "ayni" }.count
                    if !rel.isEmpty {
                        Label(same > 0 ? "Aynısı" : "Benzerleri", systemImage: same > 0 ? "repeat" : "square.on.square")
                            .font(.caption.weight(.semibold)).foregroundStyle(same > 0 ? .orange : .secondary)
                    }
                    ForEach(rel.prefix(12)) { r in
                        Button { state.openRelated(r) } label: {
                            Text("\(r.examYear) · \(r.label)").font(.caption).lineLimit(1)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background((r.kind == "ayni" ? Color.orange : Color.gray).opacity(0.15), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("\(r.kind == "ayni" ? "Aynı soru" : "Benzer soru") · \(r.examName)")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 5)
            }
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}

struct SolutionBody: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        MarkdownView(markdown: state.solutionMarkdown,
                     placeholder: state.solving ? "Kaynaklar taranıyor, çözüm hazırlanıyor…"
                                                : (state.driveReady ? "Sağdan bir çıkmış aç ve soru numarasına tıkla.<br>Çözüm 5 aşamalı şablonla burada görünecek."
                                                   : "Giriş yaptıktan sonra sağdan bir soru seç.<br>Çözüm 5 aşamalı şablonla burada görünecek."),
                     follow: state.solving)
    }
}

struct ChatPane: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Sohbet", systemImage: "bubble.left.and.bubble.right").font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if state.chatting { ProgressView().controlSize(.mini) }
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(.bar)
            Divider()
            MarkdownView(markdown: conversation,
                         placeholder: state.selectedQuestion == nil ? "Bir soru seçince burada ek soru sorabilirsin."
                                                                    : "Çözümde aklına takılanı aşağıya yaz; önceki mesajlar silinmez.",
                         follow: state.chatting, scrollKey: state.chatScrollKey)
            Divider()
            ChatInput()
        }
    }

    /// Sohbet geçmişi (eski mesajlar silinmez, aşağı doğru uzar)
    var conversation: String {
        var out = ""
        for m in state.chat {
            if m.role == "user" {
                let esc = m.text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: "\n", with: "<br>")
                out += "\n\n<div class=\"me\">\(esc)</div>\n\n"
            } else {
                out += m.text.isEmpty ? "<div class=\"typing\">Yanıt hazırlanıyor…</div>" : m.text
            }
        }
        return out
    }
}

struct ChatInput: View {
    @EnvironmentObject var state: AppState
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        let enabled = state.selectedQuestion != nil && !state.solving && !state.chatting
        HStack(alignment: .bottom, spacing: 8) {
            TextField(state.selectedQuestion == nil ? "Önce bir soru seç" : "Aklına takılanı sor… (Enter gönderir)",
                      text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit(send)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            Button(action: send) {
                Image(systemName: state.chatting ? "ellipsis.circle.fill" : "arrow.up.circle.fill").font(.system(size: 24))
            }
            .buttonStyle(.plain)
            .foregroundStyle(enabled && !text.trimmingCharacters(in: .whitespaces).isEmpty ? Color.accentColor : .secondary)
            .disabled(!enabled)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
    func send() {
        guard state.selectedQuestion != nil, !state.solving, !state.chatting else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        text = ""
        state.sendChat(t)
    }
}

struct PickTarget: Identifiable { let id: Int }

/// Giriş yapılmamışken ana ekranda görünen uyarı
struct LoginBanner: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 22)).foregroundStyle(WelcomeView.pink)
            VStack(alignment: .leading, spacing: 2) {
                Text("Giriş yapmanız gerekmektedir").font(.headline)
                Text("Soru çözmek için şunlara giriş yapın: " + state.missingLogins.joined(separator: " ve ") + ".")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Giriş yap") { withAnimation { state.showWelcome = true } }
                .buttonStyle(.borderedProminent).tint(WelcomeView.pink)
        }
        .padding(14)
        .background(WelcomeView.pink.opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
    }
}
