import Foundation
import SwiftUI

enum SolveMode: String, CaseIterable, Identifiable {
    case tekil, birlikte, ekstra
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tekil: return "Tekil"
        case .birlikte: return "Birlikte"
        case .ekstra: return "Ekstra detay"
        }
    }
    var detail: String {
        switch self {
        case .tekil: return "Tek model · model ve efor seçilebilir"
        case .birlikte: return "Ana model ağırlıklı + seçilenler"
        case .ekstra: return "Seçilenler eşit ağırlık + 2 yeni soru"
        }
    }
}

enum ConnState: Equatable {
    case unknown, checking, ok, fail(String), timeout(String), absent(String)
    /// Giriş yapılmış / kurulu mu (kontrol sürerken de görünür kalır)
    var present: Bool { if case .absent = self { return false }; return true }
    var color: Color {
        switch self {
        case .absent: return .gray
        case .ok: return .green
        case .fail: return .red
        case .timeout: return .yellow
        case .checking, .unknown: return .gray
        }
    }
    var help: String {
        switch self {
        case .ok: return "Bağlı"
        case .fail(let m): return "Bağlı değil: \(m)"
        case .timeout(let m): return "Zaman aşımı: \(m)"
        case .checking: return "Kontrol ediliyor…"
        case .unknown: return "Henüz kontrol edilmedi"
        case .absent(let m): return m
        }
    }
    var shortText: String {
        switch self {
        case .ok: return "Bağlı"
        case .fail: return "Bağlı değil"
        case .timeout: return "Zaman aşımı"
        case .checking: return "Kontrol…"
        case .unknown: return ""
        case .absent: return "Giriş yok"
        }
    }
}

enum Service: String, CaseIterable, Identifiable {
    case notebooklm, drive, gemini, claude, gpt
    var id: String { rawValue }
    var isModel: Bool { self == .gemini || self == .claude || self == .gpt }
    var title: String {
        switch self {
        case .notebooklm: return "NotebookLM"
        case .drive: return "Drive"
        case .gemini: return "Gemini"
        case .claude: return "Claude"
        case .gpt: return "GPT"
        }
    }
}

struct ExamFile: Identifiable, Codable, Hashable {
    let id: String          // Drive dosya kimliği
    let name: String
    let year: String        // "2029", "Tümü" vb.
    var localPath: String?
}

struct Question: Identifiable, Hashable {
    let index: Int          // PDF içindeki sıra (benzersiz)
    let number: Int         // PDF'teki soru numarası (bölüm içinde)
    let section: String?    // Toplu çıkmışlarda bölüm başlığı (ör. "2027 Final")
    let text: String
    let page: Int           // 0 tabanlı sayfa
    var rect: CGRect = .zero // sorunun ilk satırının sayfadaki konumu
    var explanation: String? // PDF'in sonundaki açıklamalı cevap (varsa)
    var id: Int { index }
    var label: String { section.map { "\($0) · Soru \(number)" } ?? "Soru \(number)" }
}

/// Pencerenin üstündeki ana sekmeler: Çözüm arayüzü değişmeden kalır, diğerleri kendi ekranını açar
enum AppSection: String, CaseIterable, Identifiable {
    case cozum, ogren, calis
    var id: String { rawValue }
    var title: String { self == .cozum ? "Çözüm" : self == .ogren ? "Öğren" : "Çalış" }
    var icon: String { self == .cozum ? "text.book.closed" : self == .ogren ? "rectangle.stack" : "checklist" }
}

/// Öğren sekmesinin alt sekmeleri (hepsi soldaki ortak ders listesini kullanır)
enum LearnTab: Int, CaseIterable {
    case heat, card, flash, quiz, read, links, image, note
    var title: String { ["Isı haritası", "Ders kartı", "Bilgi kartları", "Beni sına", "Okurken sor", "Bağlantılar", "Görsel kart", "Not"][rawValue] }
    /// Seçicide gösterim sırası (ham değerler kayıtlı ayarlar için sabit kalır)
    static let order: [LearnTab] = [.note, .card, .heat, .flash, .quiz, .read, .links, .image]
}

/// Çalış sekmesinin alt sekmeleri
enum CalisTab: Int, CaseIterable {
    case today, plan, weight, solve, review, mock, stats
    var title: String { ["Bugün", "Plan", "Ağırlık", "Soru çöz", "Tekrar", "Deneme", "İstatistik"][rawValue] }
}

enum TabKind: Hashable {
    case exam(ExamFile)
    case note(title: String, path: String)
    case summary(title: String, markdown: String)
}

struct DocTab: Identifiable, Hashable {
    var id = UUID()
    let title: String
    let kind: TabKind
}

struct LessonInfo: Equatable {
    var lesson: String
    var teacher: String
    var notePath: String?
}

/// Birlikte / Ekstra modunda kullanılacak bir model
struct Participant: Codable, Hashable {
    var provider: String     // claude | gemini | gpt
    var model: String
    var effort: String
    var enabled: Bool
}

struct ChatMessage: Codable, Hashable {
    let role: String         // user | assistant
    var text: String
}
