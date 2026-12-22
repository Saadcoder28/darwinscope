import DarwinScopeTelemetry
import Foundation
import Testing
@testable import DarwinScopeAppCore

@Suite struct RingBufferTests {
    @Test func keepsNewestInOrder() {
        var buffer = RingBuffer<Int>(capacity: 3)
        #expect(buffer.last == nil)
        for value in 1...5 {
            buffer.append(value)
            #expect(buffer.last == value)
        }
        #expect(buffer.elements == [3, 4, 5])
        buffer.removeAll()
        #expect(buffer.isEmpty)
    }

    @Test func raisesInvalidCapacity() {
        var buffer = RingBuffer<Int>(capacity: 0)
        buffer.append(1)
        buffer.append(2)
        #expect(buffer.elements == [2])
    }
}
