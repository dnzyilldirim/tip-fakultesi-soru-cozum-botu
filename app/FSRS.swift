import Foundation

/// FSRS-4.5 (varsayılan ağırlıklar, hedef hatırlama %90): kart ve soru tekrar aralıkları.
/// Notlar: 1 = Bilmedim, 2 = Zor, 3 = Bildim. Durum: kararlılık (gün), zorluk (1–10), son tekrar.
enum FSRS {
    static let w: [Double] = [0.4872, 1.4003, 3.7145, 13.8206, 5.1618, 1.2298, 0.8975, 0.031, 1.6474, 0.1367,
                              1.0461, 2.1072, 0.0793, 0.3246, 1.587, 0.2272, 2.8755]
    static let decay = -0.5, factor = 19.0 / 81.0, retention = 0.9

    struct State { var stab: Double; var diff: Double; var last: Double }

    static func retrievability(_ elapsedDays: Double, _ s: Double) -> Double { pow(1 + factor * elapsedDays / max(s, 0.01), decay) }

    static func interval(_ s: Double) -> Double {
        max(1, (s / factor * (pow(retention, 1 / decay) - 1)).rounded())
    }

    private static func d0(_ g: Int) -> Double { min(10, max(1, w[4] - Double(g - 3) * w[5])) }

    /// → yeni durum ve bir sonraki tekrar zamanı (Unix sn). Bilmedim: 10 dk sonra yeniden.
    static func next(_ prev: State?, grade g: Int, now: Double = Date().timeIntervalSince1970) -> (State, Double) {
        guard let p = prev, p.stab > 0 else {
            let s = w[g - 1], d = d0(g)
            return (State(stab: s, diff: d, last: now), g == 1 ? now + 600 : now + interval(s) * 86400)
        }
        let t = max(0, (now - p.last) / 86400)
        let r = retrievability(t, p.stab)
        var d = p.diff - w[6] * Double(g - 3)
        d = min(10, max(1, w[7] * d0(3) + (1 - w[7]) * d))
        let s: Double
        if g == 1 {
            s = min(p.stab, w[11] * pow(p.diff, -w[12]) * (pow(p.stab + 1, w[13]) - 1) * exp(w[14] * (1 - r)))
        } else {
            let hard = g == 2 ? w[15] : 1
            s = p.stab * (exp(w[8]) * (11 - p.diff) * pow(p.stab, -w[9]) * (exp(w[10] * (1 - r)) - 1) * hard + 1)
        }
        return (State(stab: s, diff: d, last: now), g == 1 ? now + 600 : now + interval(s) * 86400)
    }
}
