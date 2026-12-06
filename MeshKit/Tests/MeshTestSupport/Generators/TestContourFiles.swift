import Foundation

/// Small Tecplot result files for the Contour tool, with values known at every node and cell.
public enum TestContourFiles {
    /// Nodal field of the grid file: linear, so its gradient along the plane is (2, 3, 0).
    public static func f(_ x: Double, _ y: Double) -> Double { 2 * x + 3 * y }
    /// Cell field: from the cell's center, different in every cell.
    public static func c(_ cx: Double, _ cy: Double) -> Double { 100 * cx + cy }

    /// Two FEQUADRILATERAL zones of `n × n` unit quads in the plane z = 0, side by side (x 0…n,
    /// then n…2n; their common nodes are welded). Variables x y z f c g: f per node, c per cell,
    /// g = x·y per node in the first zone and passive (missing) in the second. `point`: the
    /// first zone in POINT packing (c then can't be cell-centered: it's per node there).
    public static func grid(n: Int = 2, point: Bool = false) -> String {
        var text = "TITLE = \"contour\"\nVARIABLES = \"x\" \"y\" \"z\" \"f\" \"c [Pa]\" \"g\"\n"
        let side = n + 1
        for zone in 0..<2 {
            let x0 = Double(zone * n)
            var xs: [Double] = [], ys: [Double] = []
            for j in 0..<side { for i in 0..<side { xs.append(x0 + Double(i)); ys.append(Double(j)) } }
            var cells: [Double] = []
            for j in 0..<n { for i in 0..<n { cells.append(c(x0 + Double(i) + 0.5, Double(j) + 0.5)) } }
            let usePoint = point && zone == 0
            text += "ZONE T=\"zone \(zone + 1)\", N=\(side * side), E=\(n * n), ZONETYPE=FEQUADRILATERAL, DATAPACKING=\(usePoint ? "POINT" : "BLOCK")"
            if !usePoint { text += ", VARLOCATION=([5]=CELLCENTERED)" }
            if zone == 1 { text += ", PASSIVEVARLIST=[6]" }
            text += "\n"
            func line(_ values: [Double]) { text += values.map { String($0) }.joined(separator: " ") + "\n" }
            if usePoint {
                for k in 0..<(side * side) { line([xs[k], ys[k], 0, f(xs[k], ys[k]), c(xs[k], ys[k]), xs[k] * ys[k]]) }
            } else {
                line(xs)
                line(ys)
                line(Array(repeating: 0, count: side * side))
                line(zip(xs, ys).map { f($0, $1) })
                line(cells)
                if zone == 0 { line(zip(xs, ys).map { $0 * $1 }) }
            }
            for j in 0..<n {
                for i in 0..<n {
                    let a = 1 + i + j * side
                    text += "\(a) \(a + 1) \(a + side + 1) \(a + side)\n"
                }
            }
        }
        return text
    }

    /// The grid file written to a temporary file.
    public static func writeGrid(n: Int = 2, point: Bool = false) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "contour-\(UUID()).dat")
        try grid(n: n, point: point).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
