import Foundation

/// Surface area and volume limits on the parts list (named `size` here: the area of the part's faces,
/// in the model's units squared; the volume in its units cubed). A part without a volume fails any volume limit.
public struct PartLimits: Sendable, Equatable {
    public var sizeAbove: Double?
    public var sizeBelow: Double?
    public var volumeAbove: Double?
    public var volumeBelow: Double?

    public init(sizeAbove: Double? = nil, sizeBelow: Double? = nil, volumeAbove: Double? = nil, volumeBelow: Double? = nil) {
        self.sizeAbove = sizeAbove
        self.sizeBelow = sizeBelow
        self.volumeAbove = volumeAbove
        self.volumeBelow = volumeBelow
    }

    public var isEmpty: Bool { self == PartLimits() }
    var limitsVolume: Bool { volumeAbove != nil || volumeBelow != nil }

    public func admits(size: Double, volume: Double?) -> Bool {
        if let sizeAbove, !(size > sizeAbove) { return false }
        if let sizeBelow, !(size < sizeBelow) { return false }
        guard limitsVolume else { return true }
        guard let volume else { return false }
        if let volumeAbove, !(volume > volumeAbove) { return false }
        if let volumeBelow, !(volume < volumeBelow) { return false }
        return true
    }

    /// Both sets of limits at once: the tighter of each.
    public func intersection(_ other: PartLimits) -> PartLimits {
        func tighter(_ a: Double?, _ b: Double?, _ pick: (Double, Double) -> Double) -> Double? {
            guard let a else { return b }
            guard let b else { return a }
            return pick(a, b)
        }
        return PartLimits(sizeAbove: tighter(sizeAbove, other.sizeAbove, max),
                          sizeBelow: tighter(sizeBelow, other.sizeBelow, min),
                          volumeAbove: tighter(volumeAbove, other.volumeAbove, max),
                          volumeBelow: tighter(volumeBelow, other.volumeBelow, min))
    }
}

/// What the search field asks for: words to find in part names, and limits typed as
/// "area > 20" ("size" works too) or "volume < 1000" (also ≥, ≤, >=, <=; "size>20" works too).
public struct PartQuery: Sendable, Equatable {
    /// The text to find, folded (`PartNames.folded`); empty finds every part.
    public let text: [UInt8]
    public let limits: PartLimits

    public init(text: [UInt8] = [], limits: PartLimits = PartLimits()) {
        self.text = text
        self.limits = limits
    }

    public init(parsing input: String) {
        var limits = PartLimits()
        let pattern = /(?i)\b(area|size|volume)\s*(>=|<=|≥|≤|>|<)\s*([0-9]*[.,]?[0-9]+(?:e[-+]?[0-9]+)?)/
        var rest = input
        for match in input.matches(of: pattern).reversed() {
            let value = Double(match.3.replacingOccurrences(of: ",", with: ".")) ?? 0
            let isSize = match.1.lowercased() != "volume"
            let above = [">", ">=", "≥"].contains(String(match.2))
            switch (isSize, above) {
            case (true, true): limits.sizeAbove = max(limits.sizeAbove ?? value, value)
            case (true, false): limits.sizeBelow = min(limits.sizeBelow ?? value, value)
            case (false, true): limits.volumeAbove = max(limits.volumeAbove ?? value, value)
            case (false, false): limits.volumeBelow = min(limits.volumeBelow ?? value, value)
            }
            rest.removeSubrange(match.range)
        }
        let text = rest.trimmingCharacters(in: .whitespaces)
        self.init(text: PartNames.folded(text), limits: limits)
    }
}
