import Foundation

/// Puts a saved window frame back where the user can reach all of it (015 FR-008, research R6).
public enum WindowPlacement {
    /// `saved`, moved and shrunk to lie entirely inside the visible frame of the screen it overlaps
    /// most (else the first, the main screen), never below the minimum size. Nil without screens.
    public static func place(_ saved: SessionRect, screens: [SessionRect], minWidth: Double,
                             minHeight: Double) -> SessionRect? {
        guard let first = screens.first else { return nil }
        let best = screens.max { $0.intersectionArea(with: saved) < $1.intersectionArea(with: saved) }
        let screen = (best.map { $0.intersectionArea(with: saved) } ?? 0) > 0 ? best ?? first : first
        let width = max(min(saved.width, screen.width), minWidth)
        let height = max(min(saved.height, screen.height), minHeight)
        // Inside the screen; if the minimum is larger than the screen, the top-left corner stays on it.
        let x = min(max(saved.x, screen.x), max(screen.maxX - width, screen.x))
        let y = min(max(saved.y, screen.y), max(screen.maxY - height, screen.y))
        return SessionRect(x: x, y: y, width: width, height: height)
    }
}
