/// Follows how much a value grows, in constant memory. Keeps the lowest value of each step, so that
/// memory which is taken and given back again and again does not look like growth.
struct Growth {
    private let step: Double
    private let count: Int
    private var stepStart: Double?
    private var last = 0.0
    private var lowest = 0.0
    /// Finished steps, oldest first.
    private var steps: [Double] = []

    init(steps count: Int, of step: Double) {
        self.count = count
        self.step = step
    }

    mutating func add(_ value: Double, at seconds: Double) {
        guard let start = stepStart, seconds - last <= 2 * step else {
            // The first value, or a gap too long to say anything about.
            steps = []
            stepStart = seconds
            lowest = value
            last = seconds
            return
        }
        last = seconds
        // A little early is fine: snapshots a full step apart must not slip into the next one.
        if seconds - start >= step * 0.99 {
            steps.append(lowest)
            if steps.count > count + 1 { steps.removeFirst() }
            stepStart = seconds
            lowest = value
        } else {
            lowest = min(lowest, value)
        }
    }

    /// Nil until there are enough steps.
    var result: (before: Double, growth: Double, growingSteps: Int)? {
        guard steps.count == count + 1 else { return nil }
        return (steps[0], steps[count] - steps[0], zip(steps, steps.dropFirst()).count { $0 < $1 })
    }
}
