import Foundation

// JSONEncoder sorts object keys, but sets and dictionaries keyed by dates, UUIDs or
// enums are arrays in the saved format. Keep that format and give those arrays a stable order.
protocol StorePairKey: Encodable, Hashable {
    associatedtype Order: Comparable
    var storeOrder: Order { get }
}

extension Date: StorePairKey { var storeOrder: Date { self } }
extension UUID: StorePairKey { var storeOrder: String { uuidString } }
extension DataCategory: StorePairKey { var storeOrder: String { rawValue } }
extension ReminderField: StorePairKey { var storeOrder: String { rawValue } }

extension KeyedEncodingContainer {
    mutating func encode<T: Encodable & Comparable>(_ value: Set<T>, forKey key: Key) throws {
        try encode(value.sorted(), forKey: key)
    }

    mutating func encodeIfPresent<T: Encodable & Comparable>(_ value: Set<T>?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }

    mutating func encode<PairKey: StorePairKey, V: Encodable>(_ value: [PairKey: V], forKey key: Key) throws {
        var pairs = nestedUnkeyedContainer(forKey: key)
        for (k, v) in value.sorted(by: { $0.key.storeOrder < $1.key.storeOrder }) {
            try pairs.encode(k)
            try pairs.encode(v)
        }
    }

    mutating func encodeIfPresent<PairKey: StorePairKey, V: Encodable>(_ value: [PairKey: V]?, forKey key: Key) throws {
        if let value { try encode(value, forKey: key) }
    }
}
