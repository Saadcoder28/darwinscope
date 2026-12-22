/// Fixed-capacity FIFO that overwrites its oldest element when full.
public struct RingBuffer<Element> {
    public let capacity: Int
    private var storage: [Element] = []
    /// Index of the oldest element once the buffer is full.
    private var head = 0

    /// Capacities below 1 are raised to 1.
    public init(capacity: Int) {
        self.capacity = max(capacity, 1)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }

    public var last: Element? {
        guard !storage.isEmpty else { return nil }
        return storage[(head + storage.count - 1) % storage.count]
    }

    /// Oldest first.
    public var elements: [Element] {
        Array(storage[head...] + storage[..<head])
    }

    public mutating func append(_ element: Element) {
        if storage.count < capacity {
            storage.append(element)
        } else {
            storage[head] = element
            head = (head + 1) % capacity
        }
    }

    public mutating func removeAll() {
        storage.removeAll()
        head = 0
    }
}

extension RingBuffer: Sendable where Element: Sendable {}
