import SwiftUI

struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Sol panel bölümü: kendi içinde kaydırılabilir, üstte başlık
struct SidebarSection<Content: View, Accessory: View>: View {
    let title: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { SectionHeader(title: title); accessory }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct Sidebar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        let showPanel = state.notePanel != nil
        // Not paneli yalnızca "Özet çıkar" / "Notu aç" tıklanınca görünür
        SplitView(vertical: false, autosave: showPanel ? "SidebarSplit5" : "SidebarSplitN", panes: [
            .init(view: AnyView(ModuleSection().environmentObject(state)), min: 60, initial: 92, holding: 255),
            .init(view: AnyView(ConnectionSection().environmentObject(state)), min: 50, initial: 128, holding: 254),
            .init(view: AnyView(ModeSection().environmentObject(state)), min: 50, initial: showPanel ? 170 : 250, holding: 253),
            .init(view: AnyView(LessonSection().environmentObject(state)), min: 50, initial: showPanel ? 120 : nil, holding: showPanel ? 252 : 200),
        ] + (showPanel ? [.init(view: AnyView(SummarySection().environmentObject(state)), min: 80, initial: nil, holding: 200)] : []))
        .id(showPanel)
    }
}

struct ModuleSection: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        SidebarSection(title: "MODÜL", accessory: {
            Button { openSettings() } label: { Image(systemName: "gearshape") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Ayarlar")
        }) {
            HStack(spacing: 6) {
                Text("Dönem \(state.donem)").font(.callout.weight(.medium))
                    .help("Dönem, seçtiğin Drive klasöründen gelir; Ayarlar > Hesaplar'dan değiştirilir")
                Picker("", selection: Binding(get: { state.modul }, set: { state.modul = $0; state.moduleChanged() })) {
                    ForEach(state.modules(for: state.donem), id: \.self) { Text("Modül \($0)").tag($0) }
                }.labelsHidden()
            }
            HStack(spacing: 5) {
                Label(state.notebookTitle, systemImage: "books.vertical").font(.callout.weight(.medium))
                if state.notebookMissing && !state.creatingNotebook {
                    Button("Oluştur") { state.createNotebook() }.controlSize(.mini)
                        .help("Bu modül için NotebookLM not defteri yok")
                }
            }
            IndexRow()
            if !state.prepareStatus.isEmpty {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(state.prepareStatus).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            if state.creatingNotebook || !state.createStatus.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    if state.creatingNotebook { ProgressView().controlSize(.mini) }
                    Text(state.createStatus).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                }
            }
        }
        .alert("\(state.notebookTitle) not defteri bulunamadı", isPresented: $state.askCreateNotebook) {
            Button("Hazırla") { state.createNotebook() }
            Button("Şimdi değil", role: .cancel) {}
        } message: {
            Text("NotebookLM'de bu modül için not defteri yok. Drive'daki ders notları, slaytlar ve çıkmışlarla hemen hazırlamak ister misin?")
        }
    }
}

/// Modül indeksi: kaç soru notla eşlendi; yeniden indeksleme düğmesi
struct IndexRow: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let st = state.indexStats()
        let _ = state.indexVersion
        HStack(spacing: 5) {
            if state.indexing || state.bgCompiling != nil { ProgressView().controlSize(.mini) }
            Text(state.indexing ? state.indexStatus
                 : !state.bgStatus.isEmpty ? state.bgStatus
                 : !state.indexStatus.isEmpty ? state.indexStatus
                 : st.questions == 0 ? "İndeks yok"
                 : "İndeks: \(st.mapped - st.outside) soru notla eşli" + (st.outside > 0 ? " · \(st.outside) başka modülün" : "") + (st.mapped < st.questions ? " · \(st.questions - st.mapped) bekliyor" : ""))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
            if !state.indexing && st.mapped > 0 {
                Button { state.openHeatmap() } label: { Image(systemName: "flame") }
                    .buttonStyle(.plain).foregroundStyle(.orange).help("Isı haritası: hangi derslerden, notun hangi paragraflarından soru çıkmış")
            }
            if !state.indexing {
                Button(st.questions == 0 ? "İndeksle" : "Yenile") { state.indexModule(force: st.questions > 0) }
                    .controlSize(.mini).disabled(state.exams.isEmpty || state.connections[.drive] != .ok)
                    .help("Modüldeki sınavları ayrıştırıp her soruyu ders notundaki ilgili paragrafa eşler. Yenile: tüm sınavları yeniden ayrıştırıp eşlemeleri baştan kurar.")
            }
        }
    }
}

struct ConnectionSection: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SidebarSection(title: "BAĞLANTILAR", accessory: {
            Button { state.reconnectAll() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Tüm bağlantıları yeniden test et")
        }) {
            let visible = Service.allCases.filter { (state.connections[$0] ?? .unknown).present }
            if visible.isEmpty {
                Text("Giriş yapılmış servis yok · Ayarlar > Hesaplar").font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(visible) { s in
                let c = state.connections[s] ?? .unknown
                HStack(spacing: 7) {
                    Circle().fill(c.color).frame(width: 9, height: 9)
                        .shadow(color: c == .unknown || c == .checking ? .clear : c.color.opacity(0.6), radius: 3)
                    Text(s.title).font(.callout)
                    Spacer()
                    if c == .checking { ProgressView().controlSize(.mini) }
                    else { Text(c.shortText).font(.caption2).foregroundStyle(.secondary) }
                }
                .help(c.help)
            }
        }
    }
}

struct ModeSection: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SidebarSection(title: "MOD", accessory: { EmptyView() }) {
            // Birden fazla modele giriş yapılmamışsa yalnızca Tekil
            ForEach(SolveMode.allCases.filter { $0 == .tekil || state.availableProviders.count > 1 }) { m in
                Button { state.mode = m } label: {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: state.mode == m ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(state.mode == m ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.title).font(.callout)
                            Text(m.detail).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if state.mode == m {
                    switch m {
                    case .tekil: TekilOptions().padding(.leading, 22)
                    default: PartsOptions(mode: m).padding(.leading, 22)
                    }
                }
            }
        }
    }
}

/// Model + efor seçici (efor desteklemeyen modelde "efor sabit")
struct ModelEffortPicker: View {
    @EnvironmentObject var state: AppState
    let provider: String
    @Binding var model: String
    @Binding var effort: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Model", selection: $model) {
                ForEach(state.models(for: provider), id: \.id) { Text($0.title).tag($0.id) }
            }
            if let slow = AppState.slowNote(provider: provider, model: model) {
                Label(slow, systemImage: "tortoise").font(.caption2).foregroundStyle(.orange)
            }
            let effs = state.efforts(provider: provider, model: model)
            if effs.isEmpty {
                Text("Bu modelde efor sabit").font(.caption2).foregroundStyle(.secondary)
            } else {
                Picker("Efor", selection: $effort) { ForEach(effs, id: \.self) { Text($0).tag($0) } }
            }
        }
        .onAppear(perform: fix)
        .onChange(of: model) { _, _ in fix() }
    }
    func fix() {
        let ms = state.models(for: provider)
        if !ms.isEmpty && !ms.contains(where: { $0.id == model }) { model = ms[0].id }
        let effs = state.efforts(provider: provider, model: model)
        if !effs.isEmpty && !effs.contains(effort) { effort = effs.contains("medium") ? "medium" : effs[0] }
    }
}

struct TekilOptions: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let avail = state.availableProviders
        VStack(alignment: .leading, spacing: 5) {
            if avail.isEmpty {
                Text("Giriş yapılmış model yok · Ayarlar > Hesaplar").font(.caption2).foregroundStyle(.secondary)
            } else {
                Picker("", selection: $state.tekilProvider) {
                    ForEach(avail, id: \.self) { Text(AppState.providerTitle($0)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                ModelEffortPicker(provider: state.tekilProvider, model: modelBinding, effort: $state.tekilEffort)
                    .id(state.tekilProvider)
            }
        }
        .controlSize(.small)
        .onAppear { if !avail.isEmpty && !avail.contains(state.tekilProvider) { state.tekilProvider = avail[0] } }
    }
    var modelBinding: Binding<String> {
        switch state.tekilProvider {
        case "gemini": return $state.tekilGeminiModel
        case "gpt": return $state.tekilGptModel
        default: return $state.tekilClaudeModel
        }
    }
}

/// Birlikte / Ekstra: hangi modeller kullanılacak, her birinin modeli ve eforu
struct PartsOptions: View {
    @EnvironmentObject var state: AppState
    let mode: SolveMode
    var body: some View {
        let avail = state.availableProviders
        let parts = state.parts(for: mode)
        VStack(alignment: .leading, spacing: 6) {
            if avail.isEmpty {
                Text("Giriş yapılmış model yok · Ayarlar > Hesaplar").font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(parts.filter { avail.contains($0.provider) }, id: \.provider) { p in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Toggle(AppState.providerTitle(p.provider), isOn: binding(p.provider, \.enabled))
                            .toggleStyle(.checkbox)
                        Spacer()
                        if mode == .birlikte && p.enabled {
                            Button { state.birlikteMain = p.provider; state.objectWillChange.send() } label: {
                                Text(state.birlikteMain == p.provider ? "Ana model" : "Ana yap")
                                    .font(.caption2)
                                    .foregroundStyle(state.birlikteMain == p.provider ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Çözümün omurgasını yazacak, ağırlığı taşıyan model")
                        }
                    }
                    if p.enabled {
                        ModelEffortPicker(provider: p.provider, model: binding(p.provider, \.model),
                                          effort: binding(p.provider, \.effort))
                            .padding(.leading, 18)
                    }
                }
            }
            if mode == .ekstra {
                Text("Seçilenler paralel çözer, eşit ağırlıkla birleştirilir").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
    }

    func binding<T>(_ provider: String, _ kp: WritableKeyPath<Participant, T>) -> Binding<T> {
        Binding(get: { state.parts(for: mode).first { $0.provider == provider }![keyPath: kp] },
                set: { v in
                    var list = state.parts(for: mode)
                    if let i = list.firstIndex(where: { $0.provider == provider }) { list[i][keyPath: kp] = v }
                    state.setParts(list, for: mode)
                })
    }
}

struct LessonSection: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        SidebarSection(title: "DERS / HOCA", accessory: { EmptyView() }) {
            if let l = state.lesson {
                Text(l.lesson).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text(l.teacher).font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Bir soru çözülünce burada görünecek.").font(.caption).foregroundStyle(.tertiary)
            }
            HStack(spacing: 6) {
                Button { state.openNote() } label: {
                    HStack(spacing: 4) { if state.noteLoading { ProgressView().controlSize(.mini) }; Text("Notu aç") }
                }
                Button { state.summarize() } label: { Text("Özet çıkar") }
                Button { state.openHeatmap(noteID: state.lessonNoteID) } label: { Image(systemName: "flame") }
                    .help("Bu dersin ısı haritası")
            }
            .controlSize(.small)
            .disabled(state.lesson == nil)
        }
    }
}

struct SummarySection: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Picker("", selection: Binding(get: { state.notePanel ?? "summary" }, set: { v in
                    if v == "note" { state.openNote() } else { state.summarize() }
                })) {
                    Text("Özet").tag("summary")
                    Text("Ders notu").tag("note")
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                if state.summaryLoading || state.noteLoading { ProgressView().controlSize(.mini) }
                Button { state.expandNotePanel() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Sağdaki PDF alanında aç")
                Button { state.notePanel = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Paneli kapat")
            }
            Group {
                if state.notePanel == "note" {
                    if let p = state.lesson?.notePath {
                        PDFKitView(url: URL(fileURLWithPath: p))
                    } else {
                        VStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Ders notu indiriliyor…").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    MarkdownView(markdown: state.summaryMarkdown,
                                 placeholder: state.summaryLoading ? "Özet hazırlanıyor…" : "Özet yok",
                                 compact: true)
                }
            }
            .background(Color.gray.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Ayarlar

struct SettingsView: View {
    var body: some View {
        TabView {
            AppearanceSettings().tabItem { Label("Görünüm", systemImage: "textformat") }
            AccountsSettings().tabItem { Label("Hesaplar", systemImage: "person.crop.circle") }
            TaskModelSettings().tabItem { Label("Görev modelleri", systemImage: "cpu") }
        }
    }
}

struct AccountsSettings: View {
    @EnvironmentObject var state: AppState
    let info: [Service: String] = [
        .notebooklm: "Ders notu defterleri (birincil kaynak)",
        .drive: "Ders notları ve çıkmış PDF'leri",
        .gemini: "Antigravity uygulamasından giriş",
        .claude: "Claude Code · Anthropic hesabı",
        .gpt: "Codex CLI · ChatGPT hesabı (yoksa kurulur)",
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Service.allCases) { s in
                let c = state.connections[s] ?? .unknown
                HStack(spacing: 10) {
                    Circle().fill(c.present ? c.color : Color.gray.opacity(0.4)).frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.title).font(.body.weight(.medium))
                        Text(c.present ? c.help : (info[s] ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    if c == .checking { ProgressView().controlSize(.small) }
                    Button(c == .ok ? "Yeniden giriş" : "Giriş yap") { state.login(s) }
                }
            }
            GeminiKeyRow()
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Dönem").font(.body.weight(.medium))
                    Spacer()
                    Picker("", selection: Binding(get: { state.donem }, set: { state.donem = $0; state.moduleChanged() })) {
                        ForEach(1...3, id: \.self) { Text("Dönem \($0)").tag($0) }
                    }.labelsHidden().frame(width: 120)
                }
                Text("Drive dönem klasörleri").font(.callout.weight(.medium)).padding(.top, 4)
                ForEach(1...3, id: \.self) { d in
                    HStack {
                        Text("Dönem \(d)").frame(width: 70, alignment: .leading)
                        Text(state.driveRootName(d) ?? "Seçilmedi (otomatik arama)").foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Seç") { state.pickingRootFor = d }.disabled(state.connections[.drive] != .ok)
                    }.font(.callout)
                }
            }
            Divider()
            Toggle(isOn: $state.prefetchNext) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sonraki soruyu önceden çöz")
                    Text("Bir çözümü okurken sıradaki soru arka planda çözülür; tıklayınca anında açılır. Model kullanımını biraz artırır.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $state.useNotebookLM) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Çözümde NotebookLM'i kullan")
                    Text("Kapalıyken ders notu ve çıkmışlar yerelde aranır, çözüm hemen başlar. Açıkken her soruya yaklaşık 1 dk eklenir.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Text("Giriş yaptıktan sonra bağlantıları yenile. Giriş yapılmayan servisler ana ekranda görünmez; NotebookLM yoksa ders notu Drive'dan bulunur.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Yenile") { state.reconnectAll() }
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

/// Her görev için ayrı model: indeksleme ucuz, çözüm/özet/sohbet hızlı, çelişki güçlü model
struct TaskModelSettings: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Soru çözümü").font(.body.weight(.medium))
                Text("Sol menüdeki MOD bölümünden seçilir (varsayılan: Gemini 4 Neon, low). Tüm sınavı çözerken yalnızca ana model kullanılır.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(AppState.ModelTask.allCases) { t in
                Divider()
                TaskRow(task: t)
            }
            Divider()
            HStack {
                Text("Claude varsayılan olarak kapalıdır; istersen bir göreve elle atayabilirsin.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Varsayılanlara dön") { for t in AppState.ModelTask.allCases { state.setTaskModel(t, t.fallback) } }
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

struct TaskRow: View {
    @EnvironmentObject var state: AppState
    let task: AppState.ModelTask
    var body: some View {
        let p = state.taskModel(task)
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).font(.body.weight(.medium))
                Text(task.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 190, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Picker("Sağlayıcı", selection: Binding(get: { p.provider }, set: { v in
                    var n = v == "gemini" ? task.fallback : AppState.defaultPart(v, .birlikte)
                    n.enabled = true
                    state.setTaskModel(task, n)
                })) {
                    ForEach(AppState.providers, id: \.self) { Text(AppState.providerTitle($0)).tag($0) }
                }
                ModelEffortPicker(provider: p.provider,
                                  model: Binding(get: { state.taskModel(task).model }, set: { v in var n = state.taskModel(task); n.model = v; state.setTaskModel(task, n) }),
                                  effort: Binding(get: { state.taskModel(task).effort }, set: { v in var n = state.taskModel(task); n.effort = v; state.setTaskModel(task, n) }))
                    .id(p.provider)
            }
            .controlSize(.small)
        }
    }
}

struct AppearanceSettings: View {
    @AppStorage("fontName") private var fontName = "System"
    @AppStorage("fontSize") private var fontSize = 16.0
    @AppStorage("lineSpacing") private var lineSpacing = 1.6
    @AppStorage("speechRate") private var speechRate = 0.5

    let fonts = ["System"] + NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                Picker("Yazı tipi", selection: $fontName) {
                    ForEach(fonts, id: \.self) { Text($0 == "System" ? "Sistem (SF Pro)" : $0).tag($0) }
                }
                HStack {
                    Slider(value: $fontSize, in: 12...28, step: 1) { Text("Yazı boyutu") }
                    Text("\(Int(fontSize)) pt").monospacedDigit().frame(width: 44)
                }
                HStack {
                    Slider(value: $lineSpacing, in: 1.2...2.2, step: 0.1) { Text("Satır aralığı") }
                    Text(String(format: "%.1f", lineSpacing)).monospacedDigit().frame(width: 44)
                }
                HStack {
                    Slider(value: $speechRate, in: 0.35...0.65, step: 0.05) { Text("Sesli okuma hızı") }
                    Text(String(format: "%.2f", speechRate)).monospacedDigit().frame(width: 44)
                }
            }
            Text("ÖNİZLEME").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            MarkdownView(markdown: """
            ### 1. Doğrudan Çözüm
            **Doğru cevap B) Cyclospora cayetanensis ookisti seçeneğidir.** Modifiye asit-fast boyamada *variabl* boyanır.

            | Özellik | Cryptosporidium | Cyclospora |
            | :-- | :-- | :-- |
            | Boyut | 4–6 µm | 8–10 µm |
            """)
            .frame(height: 210)
            .background(Color.gray.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(20)
        .frame(width: 520)
    }
}


/// Gemini API anahtarı: eşlemede anlamsal arama (embedding) için. Dosyada (yalnızca kullanıcı okur) tutulur, pakete girmez.
struct GeminiKeyRow: View {
    static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("CikmisCozucu/gemini_api_key")
    @State private var key = ""
    @State private var saved = FileManager.default.fileExists(atPath: GeminiKeyRow.url.path)
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(saved ? Color.green : Color.gray.opacity(0.4)).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 1) {
                Text("Gemini API anahtarı").font(.body.weight(.medium))
                Text(saved ? "Anlamsal arama açık (soru–ders eşlemesi)" : "İsteğe bağlı · aistudio.google.com/apikey").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            SecureField(saved ? "kayıtlı" : "anahtar", text: $key).frame(width: 160)
            Button(saved && key.isEmpty ? "Sil" : "Kaydet") {
                let fm = FileManager.default
                if key.isEmpty { try? fm.removeItem(at: Self.url); saved = false; return }
                try? fm.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                fm.createFile(atPath: Self.url.path, contents: Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8),
                              attributes: [.posixPermissions: 0o600])
                key = ""; saved = true
            }
        }
    }
}
