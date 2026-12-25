import Foundation

final class MemoCache<Value>: @unchecked Sendable {
    private final class Box {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private let storage = NSCache<NSString, Box>()

    init(countLimit: Int) {
        storage.countLimit = countLimit
    }

    func value(for key: String, compute: () -> Value) -> Value {
        let key = key as NSString
        if let cached = storage.object(forKey: key) { return cached.value }
        let value = compute()
        storage.setObject(Box(value), forKey: key)
        return value
    }

    func contains(_ key: String) -> Bool {
        storage.object(forKey: key as NSString) != nil
    }

    func removeAll() {
        storage.removeAllObjects()
    }
}
