import SwiftUI
import UIKit

/// Where the rows of a list are on screen, so that one of them can stay there when others come above it.
/// A list only scrolls a row to the top, the middle or the bottom, so the rest of the way is left to its scroll view.
/// It is no state: nothing is drawn from it.
@MainActor
final class RowPlaces<ID: Hashable> {
    var rows: [ID: CGRect] = [:]
    var list = CGRect.zero
    fileprivate(set) weak var scrollView: UIScrollView?
    /// The row that is on its way back to its place
    private var kept: (id: ID, top: CGFloat)?
    private var forgetting: Task<Void, Never>?
    
    /// The first row on screen that is still there after a change, if it would move. Nil at the top of the list, where new
    /// rows are to be seen.
    func rowToKeep(old: [ID], new: [ID]) -> ID? {
        // The rows are still moving after the last change
        if let kept, new.contains(kept.id) { return kept.id }
        let visible = old.enumerated().filter { rows[$0.element].map { $0.minY >= list.minY && $0.minY < list.maxY } ?? false }
        guard visible.first?.offset != 0 else { return nil }
        for (index, id) in visible {
            if let place = new.firstIndex(of: id) { return place == index ? nil : id }
        }
        return nil
    }
    
    /// Call when the rows have changed, before they are laid out.
    func keep(_ id: ID, with scroller: ScrollViewProxy) {
        // A finger on the list decides where it is
        guard let scrollView, !scrollView.isTracking, !scrollView.isDecelerating,
              let top = kept?.id == id ? kept?.top : rows[id]?.minY else { return }
        kept = (id, top)
        scroller.scrollTo(id, anchor: .top)
        forgetting?.cancel()
        forgetting = Task {
            // Whoever scrolls later must not be taken back
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            kept = nil
        }
    }
    
    /// Call when the list has scrolled.
    func didScroll() {
        guard let kept, let row = rows[kept.id], let scrollView else { return }
        self.kept = nil
        guard !scrollView.isTracking else { return }
        let way = row.minY - kept.top
        // The next change can come before the rows say where they are now
        rows = rows.mapValues { $0.offsetBy(dx: 0, dy: -way) }
        scrollView.contentOffset.y += way
    }
}

extension View {
    /// Tells `places` where this row is.
    func placed<ID: Hashable>(_ id: ID, in places: RowPlaces<ID>) -> some View {
        background(ScrollViewFinder { places.scrollView = $0 })
            .onDisappear { places.rows[id] = nil }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places.rows[id] = $0 }
    }
    
    /// Keeps what is on screen in its place when `ids` change.
    func keepsPlaces<ID: Hashable>(of ids: [ID], in places: RowPlaces<ID>, isOn: Bool) -> some View {
        ScrollViewReader { scroller in
            self
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places.list = $0 }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, _ in places.didScroll() }
                .onChange(of: ids) { old, new in
                    if isOn, let id = places.rowToKeep(old: old, new: new) { places.keep(id, with: scroller) }
                }
        }
    }
}

private struct ScrollViewFinder: UIViewRepresentable {
    let found: (UIScrollView) -> Void
    
    final class Finder: UIView {
        var found: ((UIScrollView) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var view = superview
            while let present = view, !(present is UIScrollView) { view = present.superview }
            if let scrollView = view as? UIScrollView { found?(scrollView) }
        }
    }
    
    func makeUIView(context: Context) -> Finder {
        let view = Finder()
        view.isUserInteractionEnabled = false
        view.found = found
        return view
    }
    
    func updateUIView(_ view: Finder, context: Context) {}
}
