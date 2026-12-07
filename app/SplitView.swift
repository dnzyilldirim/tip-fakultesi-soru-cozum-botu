import SwiftUI
import AppKit

/// Kenarından sürüklenerek boyutlandırılan, boyutları hatırlayan bölmeli görünüm (NSSplitView).
struct SplitView: NSViewRepresentable {
    struct Pane {
        let view: AnyView
        let min: CGFloat
        let initial: CGFloat?      // nil = kalan alanı doldurur
        var holding: Float = 250   // yüksek = pencere büyüyünce boyutunu korur
    }

    let vertical: Bool             // true: yan yana (sol|sağ), false: üst/alt
    let autosave: String
    let panes: [Pane]

    final class Coordinator: NSObject, NSSplitViewDelegate {
        var panes: [Pane] = []
        var hosts: [NSHostingView<AnyView>] = []
        var vertical = true

        func splitView(_ sv: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            // i. ayırıcının solundaki/üstündeki bölmenin başlangıcı + min
            let start = i == 0 ? 0 : (vertical ? sv.subviews[i].frame.minX : sv.subviews[i].frame.minY)
            return start + panes[i].min
        }
        func splitView(_ sv: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            let next = sv.subviews[i + 1].frame
            let end = vertical ? next.maxX : next.maxY
            return end - panes[i + 1].min
        }
        func splitView(_ sv: NSSplitView, canCollapseSubview v: NSView) -> Bool { false }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Başlangıç boyutlarını ilk gerçek yerleşimden sonra uygular (boyut 0 iken uygulanırsa bozulur)
    final class InitSplitView: NSSplitView {
        var pending: (() -> Void)?
        override func layout() {
            super.layout()
            if let p = pending, bounds.width > 50, bounds.height > 50 { pending = nil; DispatchQueue.main.async(execute: p) }
        }
    }

    func makeNSView(context: Context) -> NSSplitView {
        let sv = InitSplitView()
        sv.isVertical = vertical
        sv.dividerStyle = .paneSplitter
        sv.delegate = context.coordinator
        context.coordinator.vertical = vertical
        context.coordinator.panes = panes
        for (i, p) in panes.enumerated() {
            let h = NSHostingView(rootView: p.view)
            h.translatesAutoresizingMaskIntoConstraints = true
            sv.addArrangedSubview(h)
            sv.setHoldingPriority(NSLayoutConstraint.Priority(p.holding), forSubviewAt: i)
            context.coordinator.hosts.append(h)
        }
        sv.autosaveName = autosave
        // İlk açılışta (kayıtlı boyut yoksa) başlangıç boyutlarını uygula
        let hasSaved = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(autosave)") != nil
        if !hasSaved {
            sv.pending = {
                var pos: CGFloat = 0
                for i in 0..<(panes.count - 1) {
                    if let w = panes[i].initial {
                        pos += w
                        sv.setPosition(pos, ofDividerAt: i)
                        pos += sv.dividerThickness
                    } else if let wNext = panes[i + 1].initial, i + 1 == panes.count - 1 {
                        let total = vertical ? sv.bounds.width : sv.bounds.height
                        sv.setPosition(total - wNext - sv.dividerThickness, ofDividerAt: i)
                    }
                }
            }
        }
        return sv
    }

    func updateNSView(_ sv: NSSplitView, context: Context) {
        context.coordinator.panes = panes
        for (h, p) in zip(context.coordinator.hosts, panes) { h.rootView = p.view }
    }
}
