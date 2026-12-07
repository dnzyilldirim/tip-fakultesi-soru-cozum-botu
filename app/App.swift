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
        SplitView(vertical: true, autosave: "MainSplit", panes: [
            .init(view: AnyView(Sidebar().environmentObject(state)),
                  min: 200, initial: 236, holding: 260),
            .init(view: AnyView(SolutionPane().environmentObject(state)),
                  min: 380, initial: nil, holding: 200),
            .init(view: AnyView(RightPane(onOpenExam: { state.openExam($0) },
                                          onSelectQuestion: selectQuestion).environmentObject(state)),
                  min: 340, initial: 600, holding: 240),
        ])
        .onAppear {
            guard !started else { return }
            started = true
            state.checkConnections()
            state.loadExams()
        }
    }

    func selectQuestion(_ q: Question) {
        guard let t = state.activeTab, case .exam(let f) = t.kind else { return }
        state.select(q, in: f)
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
