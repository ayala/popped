import AppKit
import ApplicationServices
import Foundation

typealias UI = [String: Any]

struct BrowserZoom {
    let windowWidth: Int
    let windowHeight: Int
    private static let gridColumns = 6
    private static let gridRows = 2
    var columns: Int { Self.gridColumns }
    var rows: Int { Self.gridRows }
    let posterWidth: Int
    let posterHeight: Int
    let titleSize: Int
    let metaSize: Int

    static let gridSpacing = 7
    static let gridTopInset = 5
    static let gridRowSlack = 6
    static let windowPadding = 18
    static let cardPadding = 4
    static let posterRadius = 8
    static let cardRadius = posterRadius + cardPadding
    private static let browseHeaderHeight = 92
    private static let browseFooterHeight = 29

    var pageSize: Int { columns * rows }
    var cardHeight: Int { posterHeight + 2 * Self.cardPadding }
    var gridHeight: Int { rows * (cardHeight + Self.gridRowSlack) + (rows - 1) * Self.gridSpacing }

    private static let widths = [800, 900, 1000, 1120]
    static let defaultIndex = widths.count - 1

    static func layout(at index: Int) -> BrowserZoom {
        let targetWidth = widths[index]
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1400, height: 1000)
        let width = min(targetWidth, max(1, Int(visible.width) - 24 - 2 * windowPadding))
        let title = [11, 12, 14, 16][index]
        let meta = [10, 11, 12, 13][index]
        let rowWidth = width - 2 * windowPadding - (gridColumns - 1) * gridSpacing
        let columnWidth = rowWidth / gridColumns
        let portraitUnits = max(1, (columnWidth - 2 * cardPadding) / 2)
        // Give the space between the grid and footer the same inset as the window sides.
        let nonPosterHeight = 3 * windowPadding + windowPadding / gridColumns + browseHeaderHeight + browseFooterHeight
            + gridTopInset + (gridRows - 1) * (gridSpacing + gridRowSlack)
        let cardInsets = 2 * cardPadding
        let fitHeight = (Int(visible.height) - 24 - nonPosterHeight) / gridRows - cardInsets
        let units = max(1, min(portraitUnits, fitHeight / 3))
        let height = nonPosterHeight + gridRows * (3 * units + cardInsets)
        return BrowserZoom(windowWidth: width, windowHeight: height,
                           posterWidth: units * 2, posterHeight: units * 3, titleSize: title, metaSize: meta)
    }

    var resize: UI {
        // The layout supplies its own insets so movie artwork can reach the window edges.
        ["resize": ["width": windowWidth + 2 * Self.windowPadding, "height": windowHeight]]
    }

    static func index(_ value: String) -> Int {
        min(widths.count - 1, max(0, Int(value) ?? defaultIndex))
    }

    static func step(from value: String, direction: String) -> Int {
        if direction == "reset" { return defaultIndex }
        return index(String(index(value) + (direction == "-1" ? -1 : 1)))
    }

    static func move(_ index: Int, direction: String, columns: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let index = min(max(0, index), count - 1)
        let column = index % columns
        switch direction {
        case "up":
            return index >= columns ? index - columns : nil
        case "down":
            let nextRow = index - column + columns
            return nextRow < count ? min(index + columns, count - 1) : index
        case "left":
            return max(0, index - 1)
        case "right":
            return min(index + 1, count - 1)
        default:
            return index
        }
    }
}

enum SearchCaret {
    static var available: Bool { AXIsProcessTrusted() }

    // The toolkit exposes search text, but has no getter for the editor's selection.
    // Limit accessibility use to Popped's focused search field inside Alfred.
    static func moveRight(in query: String) -> Bool {
        guard available, let field = focusedSearchField(query),
              let rangeValue = attribute(field, kAXSelectedTextRangeAttribute),
              CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return false }

        var range = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return false }
        let text = query as NSString
        let end = range.location + range.length
        if range.length == 0 && end == text.length { return true }
        guard end <= text.length else { return false }
        let next = range.length > 0 ? end : NSMaxRange(text.rangeOfComposedCharacterSequence(at: end))
        var caret = CFRange(location: next, length: 0)
        if let value = AXValueCreate(.cfRange, &caret) {
            AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value)
        }
        return false
    }

    private static func focusedSearchField(_ query: String) -> AXUIElement? {
        // Alfred's embedded panel can own its field editor while another app is frontmost.
        // The workflow launcher execs this program, so the spawning host is still its parent.
        for host in [AXUIElementCreateApplication(getppid()), AXUIElementCreateSystemWide()] {
            AXUIElementSetMessagingTimeout(host, 0.25)
            guard let ref = attribute(host, kAXFocusedUIElementAttribute),
                  CFGetTypeID(ref) == AXUIElementGetTypeID() else { continue }
            let field = ref as! AXUIElement
            guard attribute(field, kAXRoleAttribute) as? String == kAXTextFieldRole,
                  attribute(field, kAXDescriptionAttribute) as? String == "Search titles",
                  (attribute(field, kAXValueAttribute) as? String ?? "") == query else { continue }
            return field
        }
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
    }
}
