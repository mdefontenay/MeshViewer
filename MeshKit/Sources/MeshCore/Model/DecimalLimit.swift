import Foundation
import Observation
import Synchronization

/// The most decimals any number in the app shows (Settings ▸ General, DESIGN.md §8.4): 2 by
/// default, or no limit. Read from any thread (an atomic) and observed by SwiftUI: a view that
/// formats a number refreshes when the limit changes.
public final class DecimalLimit: Observable, Sendable {
    public static let shared = DecimalLimit()
    public static let defaultDigits = 2
    /// What Settings accepts.
    public static let range = 0...10

    private let registrar = ObservationRegistrar()
    /// -1: no limit.
    private let stored: Atomic<Int>

    public init(digits: Int? = DecimalLimit.defaultDigits) {
        stored = Atomic(digits ?? -1)
    }

    /// nil: no limit.
    public var digits: Int? {
        get {
            registrar.access(self, keyPath: \.digits)
            let value = stored.load(ordering: .relaxed)
            return value < 0 ? nil : value
        }
        set {
            registrar.withMutation(of: self, keyPath: \.digits) {
                stored.store(newValue.map { min(max($0, Self.range.lowerBound), Self.range.upperBound) } ?? -1, ordering: .relaxed)
            }
        }
    }

    /// `decimals`, or the limit if fewer.
    public func capped(_ decimals: Int) -> Int { Self.capped(decimals, limit: digits) }

    public static func capped(_ decimals: Int, limit: Int?) -> Int {
        limit.map { min(decimals, $0) } ?? decimals
    }

    /// The decimals `significant` significant digits of `value` need (uncapped).
    public static func decimals(of value: Double, significant: Int) -> Int {
        guard value != 0, value.isFinite else { return 0 }
        return max(0, significant - 1 - Int(floor(log10(abs(value)))))
    }
}

/// A number as text, never with more decimals than `DecimalLimit`: about `significant` significant
/// digits, or between a fixed number of decimals. Parses back what it shows; given the field's
/// value (`keeping`), unedited text gives that value back, so a field never rounds it by itself.
public struct LimitedNumber: ParseableFormatStyle {
    public enum Digits: Codable, Hashable, Sendable {
        case significant(Int)
        case decimals(ClosedRange<Int>)
    }

    public var digits: Digits
    public var limit: Int?
    public var keeping: Double?

    /// - limit: read now, so a view building it refreshes when the limit changes.
    public init(_ digits: Digits, keeping: Double? = nil, limit: Int? = DecimalLimit.shared.digits) {
        (self.digits, self.keeping, self.limit) = (digits, keeping, limit)
    }

    public static func significant(_ count: Int, keeping: Double? = nil) -> LimitedNumber {
        LimitedNumber(.significant(count), keeping: keeping)
    }

    public static func decimals(_ range: ClosedRange<Int>, keeping: Double? = nil) -> LimitedNumber {
        LimitedNumber(.decimals(range), keeping: keeping)
    }

    /// The decimals `value` is shown with.
    public func fractionLength(_ value: Double) -> ClosedRange<Int> {
        switch digits {
        case .significant(let count):
            return 0...DecimalLimit.capped(DecimalLimit.decimals(of: value, significant: count), limit: limit)
        case .decimals(let range):
            let high = DecimalLimit.capped(range.upperBound, limit: limit)
            return min(range.lowerBound, high)...high
        }
    }

    public func format(_ value: Double) -> String {
        guard value.isFinite else { return value.formatted() }
        return value.formatted(.number.precision(.fractionLength(fractionLength(value))))
    }

    public var parseStrategy: Strategy { Strategy(style: self) }

    public struct Strategy: ParseStrategy {
        public var style: LimitedNumber

        public func parse(_ value: String) throws -> Double {
            if let kept = style.keeping, value == style.format(kept) { return kept }
            return try FloatingPointFormatStyle<Double>.number.parseStrategy.parse(value)
        }
    }
}

extension Double {
    /// This number with about `significant` significant digits, within the decimal limit.
    public func limited(significant: Int) -> String { LimitedNumber.significant(significant).format(self) }

    /// This number with `decimals` decimals (fewer if the limit says so).
    public func limited(decimals: ClosedRange<Int>) -> String { LimitedNumber.decimals(decimals).format(self) }

    /// A fraction as a percentage ("12.5 %") with `decimals` decimals at most, within the limit.
    public func limitedPercent(decimals: ClosedRange<Int>) -> String {
        let high = DecimalLimit.shared.capped(decimals.upperBound)
        return formatted(.percent.precision(.fractionLength(min(decimals.lowerBound, high)...high)))
    }
}
