import Foundation

/// Bounded browser-style Back/Forward navigation history across `WorkspaceMode` transitions.
/// Deduplicates consecutive identical routes and suppresses history loops during traversal.
public struct NavigationHistoryStack<Route: Equatable>: Sendable where Route: Sendable {
    public let maxEntries: Int
    public private(set) var backStack: [Route] = []
    public private(set) var forwardStack: [Route] = []

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }

    public init(maxEntries: Int = 50) {
        self.maxEntries = max(1, maxEntries)
    }

    public mutating func recordTransition(from oldRoute: Route, to newRoute: Route) {
        guard oldRoute != newRoute else { return }
        if backStack.last != oldRoute {
            backStack.append(oldRoute)
            if backStack.count > maxEntries {
                backStack.removeFirst(backStack.count - maxEntries)
            }
        }
        forwardStack.removeAll(keepingCapacity: true)
    }

    public mutating func popBack(current: Route) -> Route? {
        guard let target = backStack.popLast() else { return nil }
        if forwardStack.last != current {
            forwardStack.append(current)
            if forwardStack.count > maxEntries {
                forwardStack.removeFirst(forwardStack.count - maxEntries)
            }
        }
        return target
    }

    public mutating func popForward(current: Route) -> Route? {
        guard let target = forwardStack.popLast() else { return nil }
        if backStack.last != current {
            backStack.append(current)
            if backStack.count > maxEntries {
                backStack.removeFirst(backStack.count - maxEntries)
            }
        }
        return target
    }

    public mutating func removeAll(where shouldRemove: (Route) -> Bool) {
        backStack.removeAll(where: shouldRemove)
        forwardStack.removeAll(where: shouldRemove)
    }

    public mutating func reset() {
        backStack.removeAll(keepingCapacity: false)
        forwardStack.removeAll(keepingCapacity: false)
    }
}
