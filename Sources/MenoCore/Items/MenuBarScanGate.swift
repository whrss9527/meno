import Foundation

/// Only completed scans of an unchanged window snapshot may be reused.
public struct MenuBarScanGate: Sendable {
    public struct Window: Hashable, Sendable {
        public let id: UInt32
        public let pid: Int32
        public let x, y, width, height: Double
        public let isOnScreen: Bool
        public init(id: UInt32, pid: Int32, x: Double, y: Double, width: Double, height: Double, isOnScreen: Bool = true) {
            self.id = id; self.pid = pid
            self.x = x; self.y = y; self.width = width; self.height = height
            self.isOnScreen = isOnScreen
        }
    }
    public typealias Snapshot = Set<Window>
    private var completed: Snapshot?
    private var completedAt: ContinuousClock.Instant?
    public init() {}
    public func needsScan(_ snapshot: Snapshot?, at now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        // Unmoved windows can still hide changed Accessibility items, so a
        // full scan periodically retries items that were missing.
        guard let snapshot, let completed, let completedAt, now - completedAt < .seconds(120) else { return true }
        return snapshot != completed
    }
    public mutating func scanned(before: Snapshot?, after: Snapshot?, at now: ContinuousClock.Instant = ContinuousClock().now) {
        completed = before == after ? after : nil
        completedAt = completed == nil ? nil : now
    }
}
