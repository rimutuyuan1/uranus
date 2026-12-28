import Foundation

/// Desktop window bounds and pointer locations use Quartz's top-left origin.
/// Only the final panel and badge frames use AppKit's bottom-left origin.
struct HubDockLayout: Codable, Equatable {
    var top: CGFloat = 200
    var bottom: CGFloat = 46
    var inset: CGFloat = 0
    var shortcutRows: Int?

    mutating func synchronize(rows: Int) {
        top = max(64, top + CGFloat(rows - (shortcutRows ?? rows)) * 31)
        shortcutRows = rows
    }

    enum Edge { case top, bottom, right }
    func resized(_ edge: Edge, delta: CGPoint, width: CGFloat, height: CGFloat) -> Self {
        var result = self
        switch edge {
        case .top: result.top = max(64, min(height - bottom - 185, (top - delta.y).rounded()))
        case .bottom: result.bottom = max(36, min(height - top - 185, (bottom + delta.y).rounded()))
        case .right: result.inset = max(0, min(width - 226, (inset - delta.x).rounded()))
        }
        return result
    }

    func frame(window: CGRect, screenHeight: CGFloat, width: CGFloat) -> CGRect? {
        guard window.width >= 820, window.height >= 440, width >= 226,
              top >= 64, bottom >= 36, window.height - top - bottom >= 180 else { return nil }
        let available = min(width, window.width * 0.4, window.width - 590)
        return CGRect(x: (window.minX + 3).rounded(),
                      y: (screenHeight - window.maxY + bottom).rounded(),
                      width: floor(max(216, available - 10 - max(0, inset))),
                      height: floor(window.height - top - bottom))
    }

    static func badge(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + 92, y: frame.maxY + 4, width: 44, height: 21)
    }

    func wheelArea(window: CGRect, width: CGFloat) -> CGRect {
        CGRect(x: window.minX, y: window.minY + 164, width: width,
               height: max(0, window.height - 164 - max(46, bottom)))
    }
}

// Tolerate transient accessibility misses during pan/zoom or image changes.
// Bound the wait so a lost accessibility connection cannot strand the dock.
struct HubPreviewState {
    private(set) var visible = false
    private var misses = 0
    private var sawSidebar = false

    enum Sidebar { case controls, covered, unknown }

    // Never infer a preview merely because accessibility is unavailable.
    // A previously visible pair of controls must actually yield to a backdrop.
    mutating func observe(_ present: Bool?, sidebar: Sidebar = .unknown) {
        if sidebar == .controls { sawSidebar = true }
        let obscured = sawSidebar && sidebar == .covered
        if present == true || obscured {
            visible = true
            misses = 0
        } else if visible {
            misses += 1
            if misses >= (present == nil ? 5 : 2) { visible = false }
        }
    }
}

struct HubDockOverlays {
    enum Footer: Equatable {
        case account, usage, actions
        var clearance: CGFloat { self == .account ? 330 : 220 }
        func anchor(_ width: CGFloat) -> CGFloat {
            switch self {
            case .account: return 48
            case .usage: return width - 66
            case .actions: return width - 26
            }
        }
    }

    private(set) var editing = false
    private(set) var armedUntil: TimeInterval = 0
    private(set) var footer: Footer?
    private(set) var clicked = false
    private(set) var generation = 0
    private var measured: CGFloat?
    private var outsideSince: TimeInterval?
    private var misses = 0
    private var editorSeen = false
    private var editorMisses = 0

    private mutating func resetFooter(_ target: Footer? = nil, clicked: Bool = false) {
        generation &+= 1
        footer = target
        self.clicked = clicked
        measured = nil
        misses = 0
        outsideSince = nil
    }

    mutating func observeFooter(_ height: CGFloat?) {
        guard footer != nil else { return }
        if let height, height > 0 {
            measured = height
            misses = 0
        } else if measured != nil {
            misses += 1
            if misses >= (height == nil ? 6 : 2) { resetFooter() }
        }
    }

    mutating func observeEditor(_ visible: Bool?) {
        if visible == true {
            if !editing { resetFooter() }
            editing = true
            editorSeen = true
            editorMisses = 0
            armedUntil = 0
        } else if visible == false && editorSeen {
            editorMisses += 1
            if editorMisses >= 2 { editing = false; editorSeen = false }
        }
    }

    /// Local pointer coordinates relative to the top-left of the Desktop window.
    mutating func update(point: CGPoint, width: CGFloat, height: CGFloat, bottom: CGFloat,
                         rows: Int, total: Int, released: Bool, escape: Bool,
                         now: TimeInterval) -> CGFloat {
        if escape {
            self = Self()
            return 0
        }
        if editing {
            let done = ((width - 62)...(width - 6)).contains(point.x) && (126...158).contains(point.y)
            let inside = point.x >= 0 && point.x < width && point.y >= 120 &&
                point.y <= 166 + CGFloat(total) * 31
            if released && (done || !inside) { self = Self() }
            return 0
        }
        let moreY = 175 + CGFloat(rows) * 31
        if point.x >= 6 && point.x < width-6 && abs(point.y - moreY) <= 15 {
            armedUntil = now + (released ? 30 : 2)
        } else if released && now < armedUntil {
            armedUntil = 0
            let lastY = min(moreY + CGFloat(total - rows) * 29 + 6, height - 28)
            if point.x >= width-14 && point.x <= width+156 && abs(point.y - lastY) <= 17 {
                resetFooter()
                editing = true
                return 0
            }
        }

        let above = height - point.y
        var target: Footer?
        if point.x >= 5 && point.x < width && above >= 4 && above < min(bottom, 42) {
            target = point.x < width-93 ? .account : point.x < width-46 ? .usage : .actions
        }
        if released {
            if clicked && target == footer { resetFooter() }
            else { resetFooter(target, clicked: target != nil) }
        } else if !clicked && target != footer {
            resetFooter(target)
        }
        let tooltip: CGFloat = point.x >= width-110 && point.x < width && above >= 0 &&
            above < min(bottom, 46) ? 86 : 0
        let reserve = measured ?? (clicked ? (footer?.clearance ?? 0) : 0)
        let inside = point.x >= -12 && point.x <= max(422, width + 160) &&
            above >= 0 && above <= reserve + 12
        if clicked && measured == nil && !inside {
            if let start = outsideSince, now - start > 0.4 { resetFooter(); return 0 }
            if outsideSince == nil { outsideSince = now }
        } else { outsideSince = nil }
        return max(0, max(reserve, tooltip) - bottom)
    }

    static func clearance(_ rect: CGRect, role: String, window: CGRect, width: CGFloat,
                          anchor: CGFloat) -> CGFloat? {
        let gap = window.maxY - rect.maxY
        guard rect.minY >= window.minY, rect.minY < window.maxY - 42,
              rect.minX < window.minX + width, rect.maxX > window.minX,
              rect.minX <= anchor, rect.maxX >= anchor,
              (20...88).contains(gap), (55...720).contains(rect.width) else { return nil }
        if role == "AXGroup" && (rect.width < 140 || rect.height < 85 ||
            rect.height > min(420, window.height * 0.8)) { return nil }
        return (window.maxY - rect.minY).rounded() + 18
    }
}
