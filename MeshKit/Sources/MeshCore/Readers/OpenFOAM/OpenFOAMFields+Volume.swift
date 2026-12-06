import Foundation

/// A field inside the volume, for flows (DESIGN.md §8.15): the file's internal field as it is (per
/// cell, or per point for point fields), every piece one after the other as `OpenFOAMCells` numbers
/// them. The same file read as for the surface (`rawField` keeps the last one, so U_x, U_y and U_z read U once).
extension OpenFOAMFieldSource {
    var hasVolumeValues: Bool { true }

    func volumeValues(_ v: Int, at step: TimeStep) throws -> VolumeValues? {
        let variable = variables[v]
        guard let raw = try rawField(variable.file, step: step) else { return nil }
        let n = raw.components, component = variable.component
        let count = raw.values.count / max(n, 1)
        let out = SharedArray<Float>(count: count)
        let o = SharedPointer(out.pointer), a = SharedPointer(raw.values.pointer)
        let ranges = Parallel.ranges(count, minimum: 65_536)
        Parallel.forEach(ranges.count) { r in
            for i in ranges[r] {
                if component >= 0 {
                    o[i] = component < n ? a[i * n + component] : .nan
                } else {
                    var sum: Float = 0
                    for c in 0..<n { sum += a[i * n + c] * a[i * n + c] }
                    o[i] = sum.squareRoot()
                }
            }
        }
        withExtendedLifetime(raw) {}
        return VolumeValues(perCell: !raw.atPoints, values: out)
    }
}
