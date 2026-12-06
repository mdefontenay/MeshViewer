import Foundation
import MeshCore

/// One contour's settings, each an Undo step (a slider drag, one step) (DESIGN.md §8.12).
extension ContourController {
    func setVariable(_ id: Int, _ variable: Int) {
        update(id, String(localized: "Change Field")) {
            guard $0.variable != variable else { return }
            $0.variable = variable
            $0.unit = nil
            $0.autoRange = true
            if $0.isLog, !(canLog(variable: variable, mode: $0.mode) ?? true) { $0.isLog = false }
        }
    }

    func setMode(_ id: Int, _ mode: ContourItem.Mode) {
        update(id, mode == .gradient ? String(localized: "Show Gradient") : String(localized: "Show Value")) {
            guard $0.mode != mode else { return }
            $0.mode = mode
            $0.autoRange = true
        }
    }

    func setLog(_ id: Int, _ isLog: Bool) {
        update(id, isLog ? String(localized: "Logarithmic Scale") : String(localized: "Linear Scale")) { $0.isLog = isLog }
    }

    /// A typed range end (the unit shown): the range stops following the data.
    func setRange(_ id: Int, low: Double? = nil, high: Double? = nil) {
        guard let item = fieldItem(id), let current = scale(item) else { return }
        let newLow = low ?? current.low, newHigh = high ?? current.high
        guard newLow.isFinite, newHigh.isFinite, newLow < newHigh, !item.isLog || newLow > 0 else { return }
        update(id, String(localized: "Change Range")) {
            $0.autoRange = false
            $0.low = newLow
            $0.high = newHigh
        }
    }

    /// The range back to the data's.
    func resetRange(_ id: Int) {
        update(id, String(localized: "Automatic Range")) { $0.autoRange = true }
    }

    func setPalette(_ id: Int, _ palette: ContourPalette) {
        update(id, String(localized: "Change Colors")) { $0.palette = palette }
    }

    func setTextColor(_ id: Int, _ color: ContourItem.TextColor) {
        update(id, String(localized: "Change Text Color")) { $0.textColor = color }
    }

    func setSmooth(_ id: Int, _ smooth: Bool) {
        update(id, smooth ? String(localized: "Smooth Color") : String(localized: "Color Bands")) { $0.smooth = smooth }
    }

    func setBarStyle(_ id: Int, _ style: ContourItem.BarStyle) {
        update(id, String(localized: "Change Color Bar Style")) { $0.barStyle = style }
    }

    func setLogTicks(_ id: Int, _ log: Bool) {
        update(id, log ? String(localized: "Logarithmic Ticks") : String(localized: "Linear Ticks")) { $0.logTicks = log }
    }

    /// The color bar's labels: `ticks` of them, with equal ratios between neighbors with Log ticks.
    func ticks(_ item: ContourItem, _ scale: ContourScale) -> [Double] {
        ContourScale(low: scale.low, high: scale.high, isLog: item.logTicks && scale.low > 0).ticks(item.ticks)
    }

    /// The range slider's ends: the data's range (in the unit shown) and the range drawn.
    func rangeBounds(_ item: ContourItem) -> ClosedRange<Double>? {
        guard let scale = scale(item) else { return nil }
        var low = scale.low, high = scale.high
        var auto = item
        auto.autoRange = true
        if let data = self.scale(auto) { low = min(low, data.low); high = max(high, data.high) }
        return low < high ? low...high : nil
    }

    /// The range slider's thumbs (one Undo step per drag).
    func dragRange(_ id: Int, low: Double, high: Double) {
        guard low.isFinite, high.isFinite, low < high, let item = fieldItem(id), !item.isLog || low > 0 else { return }
        drag(id) {
            $0.autoRange = false
            $0.low = low
            $0.high = high
        }
    }

    func setShowsBar(_ id: Int, _ shows: Bool) {
        update(id, shows ? String(localized: "Show Color Bar") : String(localized: "Hide Color Bar")) { $0.showsBar = shows }
    }

    func setShowsTitle(_ id: Int, _ shows: Bool) {
        update(id, shows ? String(localized: "Show Title") : String(localized: "Hide Title")) { $0.showsTitle = shows }
    }
}
