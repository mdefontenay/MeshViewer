import Foundation
import MeshCore
import SwiftUI

/// One plot of the Plot tool (DESIGN.md §8.13), with its tab after the contours'. A Time Probe
/// plot draws a probe's value over every time step, its field chosen as a contour's.
struct PlotItem: Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case timeProbe, section
    }

    enum XAxis: String, Codable { case time, step }

    /// The line's dash pattern (the Line row's popup).
    enum LineStyle: String, Codable, CaseIterable {
        case solid, dashed, dotted, dashDot

        var title: String {
            switch self {
            case .solid: String(localized: "Solid")
            case .dashed: String(localized: "Dashed")
            case .dotted: String(localized: "Dotted")
            case .dashDot: String(localized: "Dash-Dot")
            }
        }

        /// Dashes and gaps in multiples of the width; dots are round, so they have no length of their own.
        func pattern(width: Double) -> [CGFloat] {
            let w = CGFloat(max(width, 1))
            switch self {
            case .solid: return []
            case .dashed: return [4 * w, 3 * w]
            case .dotted: return [0.01, 2 * w]
            case .dashDot: return [4 * w, 2 * w, 0.01, 2 * w]
            }
        }

        func stroke(width: Double) -> StrokeStyle {
            StrokeStyle(lineWidth: width, lineCap: self == .solid || self == .dashed ? .butt : .round,
                        lineJoin: .round, dash: pattern(width: width))
        }
    }

    /// Manual limits of one axis, in the unit shown.
    struct Limits: Codable, Equatable {
        var low: Double
        var high: Double
    }

    enum Axis { case x, y }

    /// Unique in the window among contours and plots, never reused.
    let id: Int
    var name: String
    /// Nil: no type chosen (none is available for this file).
    var kind: Kind?
    /// The probe plotted (`ContourProbe.id`); nil: none chosen.
    var probe: Int?
    /// The field, as a contour's: the file's variable, the unit shown (nil: the file unit), value or gradient.
    var variable: Int
    var unit: String?
    var mode = ContourItem.Mode.value
    var flipsX = false
    /// Negative up (pressure coefficients).
    var flipsY = false
    var logX = false
    var logY = false
    var xAxis = XAxis.time
    /// sRGB.
    var color = PlotItem.defaultColor
    /// Reference points read by Import Points… (x in the X axis's unit, y in the unit shown).
    var reference: [SIMD2<Double>] = []
    var referenceName: String?

    var lineStyle = LineStyle.solid
    static let widthRange = 0.5...12.0
    var lineWidth = 2.0
    /// Typed axis labels; nil: automatic ("Time (s)"), following the field and its unit.
    var xLabel: String?
    var yLabel: String?
    /// Manual limits; nil: automatic. X has one pair per X axis, so they survive switching Time and Step.
    var xTimeLimits: Limits?
    var xStepLimits: Limits?
    var yLimits: Limits?

    static let defaultColor = SIMD3<Float>(0.0, 0.48, 1.0)

    static func defaultName(_ number: Int) -> String { String(localized: "Plot \(number)") }

    func limits(_ axis: Axis) -> Limits? {
        switch axis {
        case .x: xAxis == .time ? xTimeLimits : xStepLimits
        case .y: yLimits
        }
    }

    mutating func setLimits(_ axis: Axis, _ limits: Limits?) {
        switch axis {
        case .x: if xAxis == .time { xTimeLimits = limits } else { xStepLimits = limits }
        case .y: yLimits = limits
        }
    }

    func label(_ axis: Axis) -> String? { axis == .x ? xLabel : yLabel }
    func flips(_ axis: Axis) -> Bool { axis == .x ? flipsX : flipsY }
    func isLog(_ axis: Axis) -> Bool { axis == .x ? logX : logY }
}

/// A plot as remembered for a file (`StoredContours.plots`): the variable by its file name.
struct StoredPlot: Codable, Equatable {
    var name: String
    var kind: PlotItem.Kind?
    var probe: Int?
    var variable: String
    var unit: String?
    var mode: ContourItem.Mode
    var flipsX: Bool
    var flipsY: Bool
    var logX: Bool
    var logY: Bool
    var xAxis: PlotItem.XAxis
    var color: [Float]
    var reference: [[Double]]?
    var referenceName: String?
    var lineStyle: PlotItem.LineStyle?
    var lineWidth: Double?
    var xLabel: String?
    var yLabel: String?
    var xTimeLimits: PlotItem.Limits?
    var xStepLimits: PlotItem.Limits?
    var yLimits: PlotItem.Limits?

    init(_ plot: PlotItem, variableName: String) {
        name = plot.name
        kind = plot.kind
        probe = plot.probe
        variable = variableName
        unit = plot.unit
        mode = plot.mode
        flipsX = plot.flipsX
        flipsY = plot.flipsY
        logX = plot.logX
        logY = plot.logY
        xAxis = plot.xAxis
        color = [plot.color.x, plot.color.y, plot.color.z]
        reference = plot.reference.isEmpty ? nil : plot.reference.map { [$0.x, $0.y] }
        referenceName = plot.referenceName
        lineStyle = plot.lineStyle
        lineWidth = plot.lineWidth
        xLabel = plot.xLabel
        yLabel = plot.yLabel
        xTimeLimits = plot.xTimeLimits
        xStepLimits = plot.xStepLimits
        yLimits = plot.yLimits
    }

    /// Back to a plot; nil if the file has no such variable now.
    func plot(id: Int, variable lookup: (String) -> Int?) -> PlotItem? {
        guard let v = lookup(variable) else { return nil }
        var plot = PlotItem(id: id, name: name, kind: kind, probe: probe, variable: v)
        plot.unit = unit
        plot.mode = mode
        plot.flipsX = flipsX
        plot.flipsY = flipsY
        plot.logX = logX
        plot.logY = logY
        plot.xAxis = xAxis
        if color.count == 3 { plot.color = SIMD3(color[0], color[1], color[2]) }
        plot.reference = (reference ?? []).compactMap { $0.count == 2 ? SIMD2($0[0], $0[1]) : nil }
        plot.referenceName = referenceName
        plot.lineStyle = lineStyle ?? .solid
        plot.lineWidth = lineWidth.map { min(max($0, PlotItem.widthRange.lowerBound), PlotItem.widthRange.upperBound) } ?? 2
        plot.xLabel = xLabel
        plot.yLabel = yLabel
        plot.xTimeLimits = xTimeLimits
        plot.xStepLimits = xStepLimits
        plot.yLimits = yLimits
        return plot
    }
}
