import CoreGraphics

/// Where the blocked screen goes over a browser window. All rects use Accessibility
/// coordinates (top-left origin).
public enum BlockedPageCover {
    public struct Sidebar: Equatable {
        public let main: CGRect
        public let strip: CGRect
        public let revealEdge: CGRect
    }

    /// Used when the browser doesn't expose its page area: everything below the toolbar.
    public static let fallbackToolbarHeight: CGFloat = 88
    /// Anything smaller isn't worth covering.
    public static let minimumSide: CGFloat = 120

    /// The page area to cover, or nil when too little of it is left.
    ///
    /// `chrome` is the browser's own bar that holds the address field.
    public static func area(page: CGRect?, window: CGRect, chrome: CGRect?) -> CGRect? {
        var cover = (page ?? CGRect(
            x: window.minX,
            y: window.minY + fallbackToolbarHeight,
            width: window.width,
            height: max(0, window.height - fallbackToolbarHeight)
        )).intersection(window)
        if let chrome {
            let overlap = cover.intersection(chrome)
            if !overlap.isEmpty {
                cover = uncovered(cover, by: overlap)
            }
        }
        guard !cover.isNull, cover.width > minimumSide, cover.height > minimumSide else { return nil }
        return cover
    }

    /// A compact sidebar has a fixed footprint whether it is parked offscreen or sliding
    /// over the page. Keep the main cover still and use a separate cover for that footprint.
    public static func compactSidebar(page: CGRect, window: CGRect, chrome: CGRect) -> Sidebar? {
        let page = page.intersection(window)
        let edgeTolerance: CGFloat = 16
        guard !page.isEmpty, chrome.height >= page.height * 0.75,
              chrome.width > 0, chrome.width < page.width / 2 else { return nil }

        let isLeft = chrome.midX < window.midX
        let windowEdge = isLeft ? window.minX : window.maxX
        let outerEdge = isLeft ? chrome.minX : chrome.maxX
        let innerEdge = isLeft ? chrome.maxX : chrome.minX
        let direction: CGFloat = isLeft ? 1 : -1
        // A regular sidebar is inside the window and alongside the page. A compact one
        // either overhangs the window edge or sits over the page when expanded.
        guard (outerEdge - windowEdge) * direction <= edgeTolerance,
              (innerEdge - windowEdge) * direction >= -edgeTolerance,
              (outerEdge - windowEdge) * direction < 0 || !chrome.intersection(page).isEmpty
        else { return nil }

        let pageEdge = isLeft ? page.minX : page.maxX
        let stripWidth = (chrome.width + edgeTolerance - abs(pageEdge - windowEdge)).rounded(.up)
        guard stripWidth > 0, page.width - stripWidth > minimumSide else { return nil }
        let strip = CGRect(x: isLeft ? page.minX : page.maxX - stripWidth,
                           y: page.minY, width: stripWidth, height: page.height)
        let main = CGRect(x: isLeft ? strip.maxX : page.minX,
                          y: page.minY, width: page.width - stripWidth, height: page.height)
        let revealEdge = CGRect(x: isLeft ? windowEdge : windowEdge - edgeTolerance,
                                y: window.minY, width: edgeTolerance, height: window.height)
        return Sidebar(main: main, strip: strip, revealEdge: revealEdge)
    }

    /// Trims `cover` on the side where `overlap` sits: left or right for a sidebar,
    /// top or bottom for a bar across the page.
    private static func uncovered(_ cover: CGRect, by overlap: CGRect) -> CGRect {
        var result = cover
        if overlap.height >= cover.height / 2 {
            if overlap.midX <= cover.midX {
                result.origin.x = overlap.maxX
                result.size.width = cover.maxX - overlap.maxX
            } else {
                result.size.width = overlap.minX - cover.minX
            }
        } else if overlap.midY <= cover.midY {
            result.origin.y = overlap.maxY
            result.size.height = cover.maxY - overlap.maxY
        } else {
            result.size.height = overlap.minY - cover.minY
        }
        return result
    }
}
