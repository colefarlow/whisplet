import Foundation

/// One Accessibility answer. "Nothing there" is a real answer from the app; a
/// timeout or a dead element is not, and must never be read as one.
enum FocusRead<Value> {
    case value(Value)
    case absent
    case failed(Int32)
}

/// The Accessibility reads focus lookup needs, for one app. Never a value.
protocol FocusReading {
    associatedtype Element
    func applicationFocus() -> FocusRead<Element>
    func systemWideFocus() -> FocusRead<Element>
    func focusedWindow() -> FocusRead<Element>
    func node(_ element: Element) -> FocusRead<(isFocused: Bool, children: [Element])>
    func owner(of element: Element) -> pid_t?
    func same(_ first: Element, _ second: Element) -> Bool
}

struct FocusMatch<Element> {
    var element: Element
    /// The app named this element itself, so it is worth waiting for it to
    /// answer again. When it did not, waiting only delays the paste.
    var namedByApplication = false
    /// Set only when the element was found by searching this focused window.
    var window: Element?
}

enum FocusFailure: Error, Equatable {
    case application(Int32), system(Int32), foreignOwner, noFocusedWindow, windowChanged
    case nothingFocused, ambiguous, incompleteSearch
}

/// Finds the focused element, trusting the app's own answer first. Only when
/// the app says it has none does it ask the system, then search the focused
/// window. Anything uncertain is a failure, never a guess.
struct FocusFinder<Reader: FocusReading> {
    let reader: Reader
    let processIdentifier: pid_t
    var maxNodes = 6_000
    var maxDepth = 200
    var searchSeconds = 0.6

    /// Slow when the app will not name its focus, so never call it on the main
    /// thread. The answer belongs to the window that was focused at the start.
    func find() throws -> FocusMatch<Reader.Element> {
        guard case .value(let window) = reader.focusedWindow() else { return try locate(in: nil) }
        let match = try locate(in: window)
        guard case .value(let current) = reader.focusedWindow(), reader.same(current, window)
        else { throw FocusFailure.windowChanged }
        return match
    }

    private func locate(in window: Reader.Element?) throws -> FocusMatch<Reader.Element> {
        switch reader.applicationFocus() {
        // The app vouches for this one. A web view's fields can belong to a
        // helper process, so its owner need not be the app.
        case .value(let element): return FocusMatch(element: element, namedByApplication: true)
        case .failed(let code): throw FocusFailure.application(code)
        case .absent: break
        }
        switch reader.systemWideFocus() {
        case .value(let element):
            guard reader.owner(of: element) == processIdentifier else { throw FocusFailure.foreignOwner }
            return FocusMatch(element: element)
        case .failed(let code): throw FocusFailure.system(code)
        case .absent: break
        }
        guard let window else { throw FocusFailure.noFocusedWindow }
        let deadline = ProcessInfo.processInfo.systemUptime + searchSeconds
        // A live page can replace elements mid-search. Start over rather than
        // accept part of a window; the deadline covers every pass.
        for _ in 0..<3 {
            var visited = 0
            guard let found = search(window, depth: 0, visited: &visited, deadline: deadline) else { continue }
            guard let element = found.first else { throw FocusFailure.nothingFocused }
            guard found.count == 1 else { throw FocusFailure.ambiguous }
            guard reader.owner(of: element) == processIdentifier else { throw FocusFailure.foreignOwner }
            return FocusMatch(element: element, window: window)
        }
        throw FocusFailure.incompleteSearch
    }

    /// Whether `match` still has focus. A searched-for element is asked
    /// directly, so the check is quick enough to run just before a paste.
    func isStillFocused(_ match: FocusMatch<Reader.Element>) -> Bool {
        switch reader.applicationFocus() {
        case .value(let element): return reader.same(element, match.element)
        case .failed: return false
        case .absent: break
        }
        switch reader.systemWideFocus() {
        case .value(let element): return reader.same(element, match.element)
        case .failed: return false
        case .absent: break
        }
        guard let window = match.window,
              case .value(let current) = reader.focusedWindow(), reader.same(current, window)
        else { return false }
        // A container stays "focused" when focus moves to a field inside it, so
        // the element must still be the innermost one.
        var visited = 0
        let found = search(match.element, depth: 1, visited: &visited,
                           deadline: ProcessInfo.processInfo.systemUptime + 0.25)
        guard let found, found.count == 1 else { return false }
        return reader.same(found[0], match.element)
    }

    /// The innermost focused elements below `element`, or nil if any part could
    /// not be read. A focused container around the editor is not a second
    /// candidate, and the window's own focus flag says nothing about a field.
    private func search(_ element: Reader.Element, depth: Int, visited: inout Int,
                        deadline: TimeInterval) -> [Reader.Element]? {
        visited += 1
        guard depth < maxDepth, visited <= maxNodes, ProcessInfo.processInfo.systemUptime < deadline,
              case .value(let node) = reader.node(element) else { return nil }
        var found: [Reader.Element] = []
        for child in node.children {
            guard let inner = search(child, depth: depth + 1, visited: &visited, deadline: deadline) else { return nil }
            for item in inner where !found.contains(where: { reader.same($0, item) }) { found.append(item) }
        }
        return found.isEmpty && node.isFocused && depth > 0 ? [element] : found
    }
}
