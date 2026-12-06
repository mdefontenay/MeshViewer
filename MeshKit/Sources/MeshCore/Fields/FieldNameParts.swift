import Foundation

/// Which part of a vector or tensor a field is: "U_x" is the x component of U, "|U|" its
/// magnitude, "UPrime2Mean_xy" one of a symmetric tensor's six.
public enum FieldComponent: String, Sendable, CaseIterable {
    case x, y, z, magnitude
    case xx, xy, xz, yx, yy, yz, zx, zy, zz

    /// After the field's name: "X", "Magnitude", "xx" (vector components capitalized, tensor ones as indices).
    var title: String {
        switch self {
        case .x: "X"
        case .y: "Y"
        case .z: "Z"
        case .magnitude: String(localized: "Magnitude")
        default: rawValue
        }
    }
}

/// A time statistic of a field (OpenFOAM's fieldAverage: "pMean", "pPrime2Mean").
public enum FieldStatistic: String, Sendable {
    /// The time average: same unit as the field.
    case mean
    /// The time average of the fluctuation squared (p'p', u'u'): the field's unit squared.
    case variance
}

/// The sections of the field menu.
public enum FieldGroup: Int, Sendable, CaseIterable, Comparable {
    case fields, timeAverages, previousSteps

    public var title: String {
        switch self {
        case .fields: String(localized: "Fields")
        case .timeAverages: String(localized: "Time Averages")
        case .previousSteps: String(localized: "Previous Step")
        }
    }

    public static func < (a: FieldGroup, b: FieldGroup) -> Bool { a.rawValue < b.rawValue }
}

/// A field name taken apart (unit already removed): "|UMean_0|" is the magnitude of UMean one
/// step back, stem "U". Every decoration is optional; the stem is looked up in the catalog.
struct FieldNameParts: Equatable {
    var stem: String
    var component: FieldComponent?
    /// OpenFOAM's old-time copies: "_0" is the previous time step, "_0_0" two back.
    var stepsBack = 0
    var statistic: FieldStatistic?

    var isDecorated: Bool { component != nil || stepsBack > 0 || statistic != nil }

    init(_ name: String) {
        var s = Substring(name)
        var component: FieldComponent?, stepsBack = 0, statistic: FieldStatistic?
        // "|U|", "mag(U)": the magnitude.
        if s.count > 2, s.first == "|", s.last == "|" {
            s = s.dropFirst().dropLast()
            component = .magnitude
        } else if s.count > 5, s.lowercased().hasPrefix("mag("), s.last == ")" {
            s = s.dropFirst(4).dropLast()
            component = .magnitude
        }
        // "_x", "_X", "_xy": a component.
        if component == nil, let underscore = s.lastIndex(of: "_"), underscore > s.startIndex,
           let c = FieldComponent(rawValue: s[s.index(after: underscore)...].lowercased()), c != .magnitude {
            component = c
            s = s[..<underscore]
        }
        // "_0" on either side of the statistic ("UMean_0": the previous step's mean).
        for pass in 0..<2 {
            while s.count > 2, s.hasSuffix("_0") {
                s = s.dropLast(2)
                stepsBack += 1
            }
            guard pass == 0 else { break }
            for (suffix, found) in [("Prime2Mean", FieldStatistic.variance), ("_prime2mean", .variance),
                                    ("Mean", .mean), ("_mean", .mean), ("_Mean", .mean)]
            where s.count > suffix.count && s.hasSuffix(suffix) {
                s = s.dropLast(suffix.count)
                statistic = found
                break
            }
            if statistic == nil { break }
        }
        self.stem = String(s)
        self.component = component
        self.stepsBack = stepsBack
        self.statistic = statistic
    }

    /// The friendly name with every decoration: "Mean Velocity X", "Previous Step Turbulent
    /// Kinetic Energy", "Resolved Reynolds Stress xx", "Pressure Variance".
    func name(base: String, kind: FieldKind?) -> String {
        var name = base
        switch statistic {
        case .mean: name = String(localized: "Mean \(name)")
        case .variance:
            if kind == .velocity || kind == .velocityMagnitude { name = String(localized: "Resolved Reynolds Stress") }
            else if component == nil { name = String(localized: "\(name) Variance") }
            else { name = String(localized: "\(name) Covariance") }
        case nil: break
        }
        if let component { name += " " + component.title }
        switch stepsBack {
        case 0: break
        case 1: name = String(localized: "Previous Step \(name)")
        case 2: name = String(localized: "Two Steps Back \(name)")
        default: name = String(localized: "\(stepsBack) Steps Back \(name)")
        }
        return name
    }
}
