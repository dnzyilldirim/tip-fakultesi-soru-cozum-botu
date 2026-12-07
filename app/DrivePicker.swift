import SwiftUI

/// Drive klasör seçici: dönemin "toplu" klasörünü seçtirir (ör. "d3 2030 toplu")
struct DriveFolderPicker: View {
    @EnvironmentObject var state: AppState
    let donem: Int        // 0 = dönemi klasör adından anla
    struct Folder: Identifiable, Hashable { let id: String; let name: String }

    @State private var path: [Folder] = []          // gezinme yolu (boş = öneriler/arama)
    @State private var items: [Folder] = []
    @State private var loading = false
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    @State private var askDonemFor: Folder?
    var hint: String { donem == 0 ? "d1 2030 toplu" : "d\(donem) 2030 toplu" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(donem == 0 ? "Dönem klasörünü seç" : "Dönem \(donem) klasörünü seç").font(.title3.weight(.semibold))
                Text("Drive'da kendi döneminin bütün yıllarını içeren **toplu** klasörü seç (ör. \"\(hint)\"). İçinde \"d1 2029\", \"d1 2028\" gibi yıl klasörleri olmalı. Dönemin klasör adından anlaşılır; ders notları ve çıkmışlar buradan taranır.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Klasör ara", text: $query).textFieldStyle(.plain).onSubmit { search(query) }
                Button("Ara") { search(query) }.controlSize(.small)
                Divider().frame(height: 16)
                Button { browse(Folder(id: "root", name: "Drive'ım"), reset: true) } label: {
                    Label("Drive'ım", systemImage: "externaldrive")
                }.controlSize(.small)
            }
            .padding(8)
            .background(Color.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

            // Yol çubuğu
            if !path.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        Button("Öneriler") { path = []; search(defaultQuery) }.buttonStyle(.link)
                        ForEach(Array(path.enumerated()), id: \.offset) { i, f in
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                            Button(f.name) { path = Array(path.prefix(i + 1)); load(f) }.buttonStyle(.link).lineLimit(1)
                        }
                    }.font(.caption)
                }
            }

            List(items) { f in
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill").foregroundStyle(.blue.opacity(0.8))
                    Text(f.name).lineLimit(1)
                    if f.name.lowercased().contains("toplu") {
                        Text("önerilen").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(WelcomeView.pink.opacity(0.15), in: Capsule()).foregroundStyle(WelcomeView.pink)
                    }
                    Spacer()
                    Button("Seç") { choose(f) }.controlSize(.small)
                    Button { browse(f) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("İçine gir")
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { browse(f) }
            }
            .overlay {
                if loading { ProgressView() }
                else if items.isEmpty { Text("Klasör bulunamadı").foregroundStyle(.secondary) }
            }
            .frame(minHeight: 260)

            HStack {
                if donem != 0, let cur = state.driveRootName(donem) {
                    Label("Şu an: \(cur)", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                }
                Spacer()
                Button("Vazgeç") { dismiss() }
                if let here = path.last, here.id != "root" {
                    Button("Bu klasörü seç: \(here.name)") { choose(here) }.buttonStyle(.borderedProminent).tint(WelcomeView.pink)
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
        .onAppear { search(defaultQuery) }
        .confirmationDialog("Bu klasör hangi döneme ait?", isPresented: Binding(get: { askDonemFor != nil }, set: { if !$0 { askDonemFor = nil } })) {
            ForEach(1...3, id: \.self) { d in
                Button("Dönem \(d)") { if let f = askDonemFor { apply(f, d) } }
            }
        } message: { Text("Klasör adından dönem anlaşılamadı.") }
    }

    func search(_ text: String) {
        path = []
        let t = text.trimmingCharacters(in: .whitespaces).isEmpty ? "toplu" : text
        run(["drivesearch", t]) { list in
            // "toplu" geçenler önce
            items = list.sorted { ($0.name.lowercased().contains("toplu") ? 0 : 1) < ($1.name.lowercased().contains("toplu") ? 0 : 1) }
        }
    }
    func browse(_ f: Folder, reset: Bool = false) {
        path = reset ? [f] : path + [f]
        load(f)
    }
    func load(_ f: Folder) { run(["drivels", f.id]) { items = $0 } }

    func run(_ args: [String], _ done: @escaping ([Folder]) -> Void) {
        loading = true; items = []
        Backend.run(args, onEvent: { e in
            if e["type"] as? String == "folders" {
                done((e["data"] as? [[String: String]] ?? []).compactMap { d in
                    guard let id = d["id"], let n = d["name"] else { return nil }
                    return Folder(id: id, name: n)
                })
            }
        }, onExit: { loading = false })
    }

    var defaultQuery: String { donem == 0 ? "toplu" : "d\(donem) toplu" }

    /// "d3 2030 toplu", "Dönem 2 …", "D1-…" → dönem numarası
    static func detectDonem(_ name: String) -> Int? {
        let n = name.lowercased().replacingOccurrences(of: "ö", with: "o")
        for pat in [#"\bd\s*0?([1-3])\b"#, #"donem\s*0?([1-3])\b"#, #"\b([1-3])\.\s*donem"#] {
            if let r = n.range(of: pat, options: .regularExpression),
               let d = Int(n[r].filter(\.isNumber).prefix(1)) { return d }
        }
        return nil
    }

    func choose(_ f: Folder) {
        if donem != 0 { apply(f, donem); return }
        if let d = Self.detectDonem(f.name) { apply(f, d) } else { askDonemFor = f }
    }

    func apply(_ f: Folder, _ d: Int) {
        if state.donem != d { state.donem = d; state.moduleChanged() }
        state.setDriveRoot(d, id: f.id, name: f.name)
        dismiss()
    }
}

/// "Nasıl kullanılır?" sayfası
struct HowToView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Nasıl kullanılır?").font(.title2.weight(.bold))

                    section("Ne işe yarar?", "text.book.closed") {
                        Text("Tıp fakültesi preklinik dönemlerinin çıkmış sorularını, **kendi ders notlarınıza dayanarak** 5 aşamalı teknikle çözer. Soruyu tıklarsınız; uygulama konuyu hangi dersin anlattığını, hocasını ve ders notundaki ilgili bölümü bulur, ardından yapay zekâ modelleriyle açıklamalı çözüm yazar. Çözümün altındaki sohbetten aklınıza takılanı sorabilir, dersin özetini ya da notun tamamını açabilirsiniz.")
                    }

                    section("Neden giriş yapmak gerekiyor?", "person.badge.key") {
                        bullet("**Google Drive**", "Ders notları ve çıkmış PDF'leri buradan okunur. Yalnızca okuma izni kullanılır; Drive'ınızda hiçbir şey değiştirilmez.")
                        bullet("**NotebookLM** (isteğe bağlı)", "Modül not defterleriyle daha kapsamlı kaynak taraması ve özet. Giriş yapılmazsa notlar doğrudan Drive'dan aranır.")
                        bullet("**Claude / Gemini / GPT**", "Çözümü yazan yapay zekâ modelleri. En az birine giriş yapmanız yeterli; birden fazlasıyla 'Birlikte' ve 'Ekstra detay' modları açılır.")
                        Text("Giriş bilgileri yalnızca bu bilgisayarda, ilgili aracın kendi alanında saklanır; uygulama hiçbir yere göndermez.")
                            .font(.callout).foregroundStyle(.secondary)
                    }

                    section("Adım adım", "list.number") {
                        step(1, "Giriş ekranındaki **Giriş yap** butonlarıyla Drive'a ve en az bir modele giriş yapın.")
                        step(2, "Drive'a giriş yaptıktan sonra **Klasör seç** ile dönemin toplu klasörünü gösterin (ör. \"d3 2030 toplu\"). Uygulama bütün yılları buradan tarar.")
                        step(3, "Dönemi ve modülü seçip **Başla**'ya basın. Sol üstten istediğiniz zaman değiştirebilirsiniz.")
                        step(4, "Sağ üstten yıl seçip bir çıkmış PDF'i açın. Toplu PDF'lerde soru şeridinin üstünden yıl bölümü seçilir.")
                        step(5, "Şeritteki **soru numarasına** tıklayın: PDF o soruya kayar ve çözüm ortada akmaya başlar. Çözülen sorular yeşil görünür ve kaydedilir.")
                        step(6, "Çözümün altındaki **sohbet** kutusuna ek sorularınızı yazın.")
                        step(7, "Sol alttaki **Özet çıkar** / **Notu aç** ile dersin özetini ya da notun tamamını görün; tam ekran butonu sağdaki PDF alanında açar.")
                    }

                    section("Modlar", "slider.horizontal.3") {
                        bullet("**Tekil**", "Tek model; modeli ve düşünme eforunu siz seçersiniz. En hızlısı.")
                        bullet("**Birlikte**", "Seçtiğiniz ana model çözümü yazar, diğerleri ikinci görüş verir.")
                        bullet("**Ekstra detay**", "Seçilen modeller paralel çözer, eşit ağırlıkla birleştirilir ve çıkma potansiyeli olan 2 yeni soru eklenir.")
                    }

                    section("İpuçları", "lightbulb") {
                        bullet("İlk açılışta", "Modülün ders notları arka planda bir kez indirilir; sonraki çözümler çok daha hızlı başlar.")
                        bullet("Kaynak", "Çözümlerde birincil kaynak her zaman sizin ders notlarınızdır; model internette arama yapmaz, notta olmayanı uydurmaz.")
                        bullet("Giriş ekranı", "Menüden ya da ⌘⇧0 ile tekrar açılır.")
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack { Spacer(); Button("Tamam") { dismiss() }.keyboardShortcut(.defaultAction) }.padding(14)
        }
        .frame(width: 620, height: 640)
    }

    func section<C: View>(_ title: String, _ icon: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(WelcomeView.pink)
            VStack(alignment: .leading, spacing: 7) { c() }.font(.callout)
        }
    }
    func bullet(_ t: LocalizedStringKey, _ d: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•").foregroundStyle(.secondary)
            (Text(t) + Text(" — ") + Text(d)).fixedSize(horizontal: false, vertical: true)
        }
    }
    func step(_ n: Int, _ t: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").font(.caption.weight(.bold)).foregroundStyle(.white)
                .frame(width: 18, height: 18).background(WelcomeView.pink, in: Circle())
            Text(t).fixedSize(horizontal: false, vertical: true)
        }
    }
}
