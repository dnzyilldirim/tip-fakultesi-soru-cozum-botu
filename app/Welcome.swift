import SwiftUI

/// Açılış ekranı: logo, bağlantı kontrolü, (ilk açılışta) dönem/modül seçimi, son çözülen sorular
struct WelcomeView: View {
    @EnvironmentObject var state: AppState
    @State private var appeared = false
    @State private var pulse = false
    @State private var recent: [AppState.RecentItem] = []
    @State private var showHowTo = false
    static let pink = Color(red: 0.90, green: 0.0, blue: 0.49)

    var anyChecking: Bool { state.connections.values.contains { $0 == .checking || $0 == .unknown } }

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            RadialGradient(colors: [Self.pink.opacity(0.10), .clear], center: .top, startRadius: 0, endRadius: 700)
                .ignoresSafeArea()

            VStack(spacing: 26) {
                header
                HStack(alignment: .top, spacing: 18) {
                    card(title: "BAĞLANTILAR") { connections }
                    card(title: state.onboarded ? "SON ÇÖZÜLENLER" : "BAŞLARKEN") {
                        if state.onboarded { recentList } else { moduleSetup }
                    }
                }
                .frame(maxWidth: 760)
                .opacity(appeared ? 1 : 0).offset(y: appeared ? 0 : 14)

                Button { start() } label: {
                    Text(anyChecking ? "Bağlantılar kontrol ediliyor…" : "Başla")
                        .font(.body.weight(.semibold))
                        .frame(width: 220, height: 34)
                }
                .buttonStyle(.borderedProminent).tint(Self.pink)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .opacity(appeared ? 1 : 0)

                footer.opacity(appeared ? 1 : 0)
            }
            .padding(40)
        }
        .sheet(isPresented: $showHowTo) { HowToView() }
        .onAppear {
            recent = state.recentActivity()
            withAnimation(.easeOut(duration: 0.7).delay(0.15)) { appeared = true }
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { pulse = true }
        }
    }

    // MARK: Parçalar

    var header: some View {
        VStack(spacing: 14) {
            ZStack {
                // Bağlantılar kontrol edilirken logonun çevresinde nabız halkası
                Circle().stroke(Self.pink.opacity(anyChecking ? 0.35 : 0), lineWidth: 2)
                    .frame(width: 128, height: 128)
                    .scaleEffect(pulse ? 1.12 : 0.96)
                    .opacity(pulse ? 0.2 : 0.9)
                Image(nsImage: NSImage(named: "logo") ?? NSImage())
                    .resizable().interpolation(.high)
                    .frame(width: 112, height: 112)
                    .clipShape(Circle())
                    .shadow(color: Self.pink.opacity(0.25), radius: 14, y: 4)
            }
            .scaleEffect(appeared ? 1 : 0.85).opacity(appeared ? 1 : 0)

            VStack(spacing: 4) {
                Text("Legal Sebeplerle Adını Yazamadığım Ama Herkesin Bildiği Tıp Fakültesi")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 560)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Soru Çözüm Botu").font(.system(size: 20, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                Button { showHowTo = true } label: {
                    Label("Nasıl kullanılır?", systemImage: "questionmark.circle")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.plain).foregroundStyle(Self.pink).padding(.top, 6)
            }
            .opacity(appeared ? 1 : 0)
        }
    }

    var footer: some View {
        VStack(spacing: 5) {
            Text("Deniz Yıldırım'ın Hayratıdır")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 3) {
                Text("Hata ve öneriler için").foregroundStyle(.tertiary)
                Link("denizzyilldirimm@gmail.com", destination: URL(string: "mailto:denizzyilldirimm@gmail.com")!)
                    .foregroundStyle(Self.pink.opacity(0.85))
                Text("adresinden ulaşabilirsiniz.").foregroundStyle(.tertiary)
            }
            .font(.caption)
        }
    }

    func card<C: View>(title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).tracking(0.6)
            content()
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading).frame(height: 330)
        .background(.background.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.separator.opacity(0.6)))
    }

    var connections: some View {
        VStack(spacing: 10) {
            ForEach(Array(Service.allCases.enumerated()), id: \.element) { i, s in
                let c = state.connections[s] ?? .unknown
                HStack(spacing: 10) {
                    statusIcon(c).frame(width: 18)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.title).font(.callout.weight(.medium))
                        Text(c == .checking || c == .unknown ? "Kontrol ediliyor…" : c.help)
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if needsLogin(c) {
                        Button("Giriş yap") { state.login(s) }.controlSize(.small)
                    }
                }
                .opacity(appeared ? 1 : 0).offset(x: appeared ? 0 : -10)
                .animation(.easeOut(duration: 0.45).delay(0.25 + Double(i) * 0.09), value: appeared)
                .animation(.spring(duration: 0.4), value: c)
                if s == .drive && c == .ok && state.onboarded { driveFolderRow.padding(.leading, 28) }
            }
        }
    }

    /// Drive'a giriş yapıldıktan sonra: kendi döneminin toplu klasörü (dönem klasörden anlaşılır)
    var driveFolderRow: some View {
        let name = state.driveRootName(state.donem)
        return HStack(spacing: 8) {
            Image(systemName: name == nil ? "folder.badge.questionmark" : "folder.fill")
                .foregroundStyle(name == nil ? Self.pink : .blue.opacity(0.8))
            VStack(alignment: .leading, spacing: 0) {
                Text(name ?? "Dönem klasörünü seç").font(.caption.weight(.medium)).lineLimit(1)
                Text(name == nil ? "Ders notları ve çıkmışlar buradan taranır" : "Dönem \(state.donem)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button(name == nil ? "Klasör seç" : "Değiştir") { state.pickingRootFor = 0 }
                .controlSize(.small)
                .buttonStyle(.borderedProminent).tint(name == nil ? Self.pink : .gray)
                .disabled(state.connections[.drive] != .ok)
        }
        .padding(8)
        .background((name == nil ? Self.pink : Color.gray).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    func needsLogin(_ c: ConnState) -> Bool {
        switch c { case .fail, .absent, .timeout: return true; default: return false }
    }

    @ViewBuilder func statusIcon(_ c: ConnState) -> some View {
        switch c {
        case .checking, .unknown: ProgressView().controlSize(.small)
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).transition(.scale.combined(with: .opacity))
        case .timeout: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.yellow).transition(.scale)
        case .fail: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).transition(.scale)
        case .absent: Image(systemName: "circle.dashed").foregroundStyle(.secondary).transition(.scale)
        }
    }

    var moduleSetup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Drive'dan kendi döneminin klasörünü seç, sonra çalışacağın modülü belirle. Modülü sol üstten istediğin zaman değiştirebilirsin.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if state.connections[.drive] == .ok {
                driveFolderRow
            } else {
                Text("Önce Drive'a giriş yap; ardından burada dönem klasörünü seçeceksin.")
                    .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
            if state.driveRootName(state.donem) != nil || state.onboarded {
                Picker("Modül", selection: Binding(get: { state.modul }, set: { state.modul = $0; state.moduleChanged() })) {
                    ForEach(state.modules(for: state.donem), id: \.self) { Text("Modül \($0)").tag($0) }
                }
            }
            Divider().padding(.vertical, 2)
            VStack(alignment: .leading, spacing: 6) {
                Text("Ders notları nereden okunsun?").font(.callout.weight(.medium))
                Picker("", selection: $state.useNotebookLM) {
                    Text("Yerel indirme (hızlı)").tag(false)
                    Text("NotebookLM").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                Text("Daha sonra ayarlardan değiştirebilirsiniz.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    var recentList: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("D\(state.donem) M\(state.modul)", systemImage: "books.vertical").font(.callout.weight(.medium))
                Spacer()
                Menu("Modül değiştir") {
                    ForEach(state.modules(for: state.donem), id: \.self) { m in
                        Button("Modül \(m)") { state.modul = m; state.moduleChanged() }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize().foregroundStyle(Self.pink)
            }
            .padding(.bottom, 4)
            if recent.isEmpty {
                Text("Henüz işlem yok.").font(.callout).foregroundStyle(.tertiary)
            } else {
                Text("Son işlemler").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            ForEach(recent) { r in
                Button { state.openRecent(r) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: r.noteID != nil ? "book" : "checkmark.circle").font(.caption).foregroundStyle(.secondary).frame(width: 14)
                        VStack(alignment: .leading, spacing: 1) {
                            if r.noteID != nil {
                                Text(AppState.shortLesson(r.lesson)).font(.callout).lineLimit(1)
                                Text("\((LearnTab(rawValue: r.tab) ?? .card).title) · D\(r.donem) M\(r.modul)").font(.caption2).foregroundStyle(.secondary)
                            } else {
                                Text("\(r.label) · \(r.examName.replacingOccurrences(of: ".pdf", with: ""))")
                                    .font(.callout).lineLimit(1)
                                if !r.lesson.isEmpty {
                                    Text(r.lesson).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 5).padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(Color.gray.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    func start() {
        state.onboarded = true
        withAnimation(.easeInOut(duration: 0.35)) { state.showWelcome = false }
    }
}
