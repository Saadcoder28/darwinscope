import DarwinScopeStore
import Testing

@Suite struct RollupTests {
    @Test func holdsItsValues() {
        let rollup = Rollup(mean: 2, minimum: 1, maximum: 3, coveredNanoseconds: 4)
        #expect(rollup.mean == 2 && rollup.minimum == 1 && rollup.maximum == 3)
    }
}
