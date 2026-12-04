import Foundation

/// 単純な LRU キャッシュ（容量を超えたら最も古く使われたものから捨てる）。
public struct LRUCache<Key: Hashable, Value> {
    public let capacity: Int
    private var dict: [Key: Value] = [:]
    private var order: [Key] = [] // 先頭が最古

    public init(capacity: Int) { self.capacity = max(1, capacity) }

    public var count: Int { dict.count }

    public mutating func get(_ key: Key) -> Value? {
        guard let v = dict[key] else { return nil }
        touch(key)
        return v
    }

    public mutating func set(_ key: Key, _ value: Value) {
        if dict[key] != nil { touch(key) } else { order.append(key) }
        dict[key] = value
        while dict.count > capacity, let oldest = order.first {
            order.removeFirst()
            dict.removeValue(forKey: oldest)
        }
    }

    private mutating func touch(_ key: Key) {
        if let i = order.firstIndex(of: key) { order.remove(at: i) }
        order.append(key)
    }
}
