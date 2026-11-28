import AppKit
import ApplicationServices

/// Minimal Accessibility helpers. Searches are depth-limited: the Farhand app's tree has
/// a cycle (CLAUDE.md, Gotchas).
enum AX {
    static func app(_ pid: pid_t) -> AXUIElement {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, 2)
        return e
    }

    static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func string(_ e: AXUIElement, _ name: String) -> String? { attr(e, name) as? String }

    static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = attr(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func children(_ e: AXUIElement) -> [AXUIElement] {
        (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func windows(_ app: AXUIElement) -> [AXUIElement] {
        (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    /// Every label-like string of an element: title, description, value, identifier.
    static func labels(_ e: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXValueAttribute]
            .compactMap { string(e, $0) }.filter { !$0.isEmpty }
    }

    static func find(_ root: AXUIElement, depth: Int = 12, where match: (AXUIElement) -> Bool) -> AXUIElement? {
        var seen = 0
        func walk(_ e: AXUIElement, _ d: Int) -> AXUIElement? {
            seen += 1
            if seen > 4000 || d > depth { return nil }
            if match(e) { return e }
            for c in children(e) { if let hit = walk(c, d + 1) { return hit } }
            return nil
        }
        return walk(root, 0)
    }

    static func all(_ root: AXUIElement, depth: Int = 12, where match: (AXUIElement) -> Bool) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var seen = 0
        func walk(_ e: AXUIElement, _ d: Int) {
            seen += 1
            if seen > 4000 || d > depth { return }
            if match(e) { out.append(e) }
            for c in children(e) { walk(c, d + 1) }
        }
        walk(root, 0)
        return out
    }

    /// Identifier (or title) of the system-wide focused element.
    static func focusedIdentifier() -> String? {
        let sys = AXUIElementCreateSystemWide()
        guard let e = element(sys, kAXFocusedUIElementAttribute) else { return nil }
        return string(e, kAXIdentifierAttribute) ?? string(e, kAXTitleAttribute) ?? role(e)
    }

    /// Center of an element's frame, in global top-left points.
    static func center(_ e: AXUIElement) -> CGPoint? {
        guard let pv = attr(e, kAXPositionAttribute), let sv = attr(e, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        return CGPoint(x: p.x + s.width / 2, y: p.y + s.height / 2)
    }

    static func role(_ e: AXUIElement) -> String { string(e, kAXRoleAttribute) ?? "" }

    static func button(in root: AXUIElement, labeled label: String, prefix: Bool = false) -> AXUIElement? {
        find(root) { e in
            [kAXButtonRole, "AXLink"].contains(role(e)) && labels(e).contains { prefix ? $0.hasPrefix(label) : $0 == label }
        }
    }

    @discardableResult
    static func press(_ e: AXUIElement, _ action: String = kAXPressAction) -> Bool {
        AXUIElementPerformAction(e, action as CFString) == .success
    }

    static func set(_ e: AXUIElement, _ name: String, _ value: AnyObject) -> Bool {
        AXUIElementSetAttributeValue(e, name as CFString, value) == .success
    }

    /// Static texts and text fields under `root`, in tree order.
    static func texts(_ root: AXUIElement) -> [String] {
        all(root) { [kAXStaticTextRole, kAXTextFieldRole].contains(role($0)) }
            .compactMap { string($0, kAXValueAttribute) ?? string($0, kAXTitleAttribute) }
    }

    /// Indented outline of the tree (role, labels, actions), for debugging.
    static func dump(_ root: AXUIElement, depth: Int = 8) -> String {
        var out = ""
        var seen = 0
        func walk(_ e: AXUIElement, _ d: Int) {
            seen += 1
            if seen > 1500 || d > depth { return }
            var names: CFArray?
            AXUIElementCopyActionNames(e, &names)
            let acts = (names as? [String]) ?? []
            out += String(repeating: "  ", count: d) + role(e) + " " + labels(e).joined(separator: " | ")
                + (acts.isEmpty ? "" : "  [" + acts.joined(separator: ",") + "]") + "\n"
            for c in children(e) { walk(c, d + 1) }
        }
        walk(root, 0)
        return out
    }

    /// Polls `body` for up to `timeout` seconds while the main run loop keeps running.
    static func wait<T>(_ timeout: TimeInterval, _ body: () -> T?) -> T? {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if let v = body() { return v }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < end
        return nil
    }
}
