import Foundation
import Observation
import Synchronization
import Testing
@testable import MeshCore

/// The decimal limit (DESIGN.md §8.4): no number shows more decimals than Settings allow.
struct DecimalLimitTests {
    /// Decimals after the point in `text` (its mantissa if scientific).
    static func decimals(_ text: String) -> Int {
        let mantissa = text.split(separator: "E").first.map(String.init) ?? text
        return mantissa.split(separator: Locale.current.decimalSeparator.map(Character.init) ?? ".").dropFirst().first?.count ?? 0
    }

    @Test(arguments: [0, 1, 2, 3, 6])
    func numbersNeverExceedTheLimit(limit: Int) {
        let values = [0, 1, -1, 0.5, 3.14159265, 12.345678, 0.0123456, 0.000123, 98765.4321, 1e-9, 1234567.891]
        for value in values {
            for digits in [LimitedNumber.Digits.significant(4), .significant(10), .decimals(0...5), .decimals(3...3)] {
                let text = LimitedNumber(digits, limit: limit).format(value)
                #expect(Self.decimals(text) <= limit, "\(text): \(digits) at limit \(limit)")
            }
        }
    }

    @Test func noLimitKeepsTheSignificantDigits() {
        #expect(LimitedNumber(.significant(4), limit: nil).format(0.0123456) == "0.01235")
        #expect(LimitedNumber(.significant(4), limit: 2).format(0.0123456) == "0.01")
        #expect(LimitedNumber(.decimals(2...2), limit: 1).format(1.5) == "1.5")
        #expect(LimitedNumber(.decimals(2...2), limit: nil).format(1.5) == "1.50")
    }

    /// A field's unedited text gives its value back unrounded; edited text is parsed.
    @Test func unchangedTextKeepsTheValue() throws {
        let style = LimitedNumber(.significant(6), keeping: 1.23456, limit: 2)
        #expect(style.format(1.23456) == "1.23")
        #expect(try style.parseStrategy.parse("1.23") == 1.23456)
        #expect(try style.parseStrategy.parse("1.5") == 1.5)
    }

    @Test func theLimitIsObservedAndClamped() {
        let limit = DecimalLimit(digits: 2)
        let changed = Atomic(false)
        withObservationTracking { _ = limit.digits } onChange: { changed.store(true, ordering: .relaxed) }
        limit.digits = 99
        let didChange = changed.load(ordering: .relaxed)
        #expect(didChange)
        #expect(limit.digits == DecimalLimit.range.upperBound)
        limit.digits = nil
        #expect(limit.digits == nil)
        #expect(limit.capped(7) == 7)
    }
}
