import Foundation

/// Tracks outstanding challenges. A challenge can be redeemed once, before it
/// expires, by the device it was issued to. Redeeming removes it, so a
/// captured assertion can never be replayed.
public final class ChallengeStore<Pending> {
    private struct Entry {
        let deviceID: String
        let expiresAt: Date
        let pending: Pending
    }

    private var entries: [String: Entry] = [:]
    private let lock = NSLock()
    private let capacity: Int

    public init(capacity: Int = 64) {
        self.capacity = capacity
    }

    public func insert(challengeID: String, deviceID: String, expiresAt: Date, pending: Pending, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        purge(now: now)
        if entries.count >= capacity, let oldest = entries.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
            entries.removeValue(forKey: oldest)
        }
        entries[challengeID] = Entry(deviceID: deviceID, expiresAt: expiresAt, pending: pending)
    }

    /// Removes and returns the pending challenge, or throws why it can't be used.
    public func redeem(challengeID: String, deviceID: String, now: Date = Date()) throws -> Pending {
        lock.lock(); defer { lock.unlock() }
        guard let entry = entries.removeValue(forKey: challengeID) else {
            throw TapLoginError.challengeReused
        }
        guard entry.deviceID == deviceID else { throw TapLoginError.challengeReused }
        guard now <= entry.expiresAt else { throw TapLoginError.challengeExpired }
        return entry.pending
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return entries.count
    }

    private func purge(now: Date) {
        entries = entries.filter { $0.value.expiresAt >= now }
    }
}

/// Sliding-window rate limiter. Failures are counted per key (device ID or
/// remote address) and globally; after too many failures in the window the
/// key is locked out until the window passes.
public final class RateLimiter {
    private var events: [String: [Date]] = [:]
    private let lock = NSLock()
    public let window: TimeInterval
    public let maxPerKey: Int
    public let maxGlobal: Int
    private static let globalKey = "*"

    public init(window: TimeInterval = 60, maxPerKey: Int = 5, maxGlobal: Int = 30) {
        self.window = window
        self.maxPerKey = maxPerKey
        self.maxGlobal = maxGlobal
    }

    /// True when `key` may make another attempt now.
    public func allows(_ key: String, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        prune(now: now)
        return (events[key]?.count ?? 0) < maxPerKey && (events[Self.globalKey]?.count ?? 0) < maxGlobal
    }

    /// Records one attempt (call for every hello) or one failure, depending
    /// on how the caller uses it.
    public func record(_ key: String, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        events[key, default: []].append(now)
        events[Self.globalKey, default: []].append(now)
    }

    public func reset(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        events.removeValue(forKey: key)
    }

    private func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-window)
        for (key, dates) in events {
            let kept = dates.filter { $0 > cutoff }
            events[key] = kept.isEmpty ? nil : kept
        }
    }
}
