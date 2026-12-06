import Foundation
import simd

/// Local coordinate systems (DESIGN.md §5.15): CORD2R/C/S (three points in a reference system)
/// and CORD1R/C/S (three grid points), rectangular, cylindrical (R, θ°, Z) or spherical
/// (R, θ°, φ°). Grids given in a local system (their CP) are placed in the basic one.
struct NastranCoordinateCard: Sendable {
    typealias Kind = NastranFrame.Kind
    var id: Int
    var kind: Kind
    /// CORD2: the reference system and the points A (origin), B (on +Z) and C (in the XZ plane).
    var reference = 0
    var points: [SIMD3<Double>] = []
    /// CORD1: the three grid points instead.
    var grids: [Int] = []
}

/// A resolved system: origin and axes in the basic system.
public struct NastranFrame: Sendable {
    public enum Kind: Sendable { case rectangular, cylindrical, spherical }
    public var kind: Kind
    public var origin: SIMD3<Double>
    public var axes: simd_double3x3

    public static let basic = NastranFrame(kind: .rectangular, origin: .zero, axes: matrix_identity_double3x3)

    /// A point given in this system, in the basic one.
    @inline(__always)
    func basic(_ local: SIMD3<Double>) -> SIMD3<Double> {
        let cartesian: SIMD3<Double>
        switch kind {
        case .rectangular:
            cartesian = local
        case .cylindrical:
            let t = local.y * .pi / 180
            cartesian = SIMD3(local.x * cos(t), local.x * sin(t), local.z)
        case .spherical:
            let t = local.y * .pi / 180, f = local.z * .pi / 180
            cartesian = SIMD3(local.x * sin(t) * cos(f), local.x * sin(t) * sin(f), local.x * cos(t))
        }
        return origin + axes * cartesian
    }

    /// The system's directions at a point (basic coordinates) as basic vectors, in columns: x y z,
    /// R θ z (cylindrical) or R θ φ (spherical). A vector given in the system is `basis(at:) × v`.
    /// On the axis, θ (and φ) are 0, as Nastran takes them.
    public func basis(at point: SIMD3<Double>) -> simd_double3x3 {
        guard kind != .rectangular else { return axes }
        let local = axes.transpose * (point - origin)
        let phi = atan2(local.y, local.x), cp = cos(phi), sp = sin(phi)
        if kind == .cylindrical {
            return axes * simd_double3x3(columns: (SIMD3(cp, sp, 0), SIMD3(-sp, cp, 0), SIMD3(0, 0, 1)))
        }
        let theta = atan2((local.x * local.x + local.y * local.y).squareRoot(), local.z), ct = cos(theta), st = sin(theta)
        return axes * simd_double3x3(columns: (SIMD3(st * cp, st * sp, ct), SIMD3(ct * cp, ct * sp, -st), SIMD3(-sp, cp, 0)))
    }

    /// From an origin, a point on +Z and a point in the XZ plane (basic coordinates).
    init?(kind: Kind, a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>) {
        let ab = b - a, ac = c - a
        guard simd_length(ab) > 0 else { return nil }
        let z = simd_normalize(ab)
        let yRaw = simd_cross(z, ac)
        guard simd_length(yRaw) > simd_length(ab) * 1e-12 else { return nil }
        let y = simd_normalize(yRaw)
        let x = simd_cross(y, z)
        self.init(kind: kind, origin: a, axes: simd_double3x3(columns: (x, y, z)))
    }

    public init(kind: Kind, origin: SIMD3<Double>, axes: simd_double3x3) {
        self.kind = kind
        self.origin = origin
        self.axes = axes
    }
}

enum NastranCoordinates {
    /// Resolves every system (each may refer to systems or grids defined anywhere), then moves
    /// the grids given in a local system to the basic one, in place.
    /// - Parameters: `xyz` 3 per grid (as written), `cp` each grid's system, `index` grid ID → grid.
    /// Returns the systems resolved (only the basic one when no grid needs any and `resolveAll` is off:
    /// `resolveAll` asks for them all, for results in grids' output systems).
    @discardableResult
    static func apply(_ cards: [NastranCoordinateCard], xyz: SharedArray<Double>, cp: SharedArray<Int32>,
                      index: (Int) -> Int, resolveAll: Bool = false) throws -> [Int: NastranFrame] {
        let grids = cp.count
        let c = cp.pointer
        let ranges = Parallel.ranges(grids, minimum: 16_384)
        let needsFrames = Parallel.map(ranges.count) { r in ranges[r].contains { c[$0] != 0 } }.contains(true)
        guard needsFrames || resolveAll || cards.contains(where: { !$0.grids.isEmpty }) else { return [0: .basic] }

        var frames: [Int: NastranFrame] = [0: .basic]
        var pending = cards.filter { $0.id != 0 }
        let p = xyz.pointer
        func gridPosition(_ id: Int) -> SIMD3<Double>?? {
            let g = index(id)
            guard g >= 0 else { return .some(nil) } // no such grid
            guard let frame = frames[Int(c[g])] else { return nil } // not yet
            return frame.basic(SIMD3(p[g * 3], p[g * 3 + 1], p[g * 3 + 2]))
        }
        while !pending.isEmpty {
            var progress = false
            var left: [NastranCoordinateCard] = []
            for card in pending {
                var points: [SIMD3<Double>] = []
                if card.grids.isEmpty {
                    guard let reference = frames[card.reference] else { left.append(card); continue }
                    points = card.points.map(reference.basic)
                } else {
                    var ready = true
                    for id in card.grids {
                        switch gridPosition(id) {
                        case .some(.some(let point)): points.append(point)
                        case .some(.none):
                            throw MeshReadError.invalidNastran(String(localized: "coordinate system \(card.id) uses grid \(id), which isn’t defined."))
                        case .none: ready = false
                        }
                    }
                    guard ready else { left.append(card); continue }
                }
                guard points.count == 3, let frame = NastranFrame(kind: card.kind, a: points[0], b: points[1], c: points[2]) else {
                    throw MeshReadError.invalidNastran(String(localized: "coordinate system \(card.id) has no valid axes."))
                }
                frames[card.id] = frame
                progress = true
            }
            pending = left
            if !progress, let card = pending.first {
                throw MeshReadError.invalidNastran(card.grids.isEmpty
                    ? String(localized: "coordinate system \(card.id) refers to system \(card.reference), which isn’t defined.")
                    : String(localized: "coordinate system \(card.id) can’t be placed: its grids depend on it."))
            }
        }

        // Grids in a local system → basic, in parallel; an unknown system stops the read.
        let out = SharedPointer(p)
        let missing = Parallel.map(ranges.count) { r -> Int32? in
            for g in ranges[r] where c[g] != 0 {
                guard let frame = frames[Int(c[g])] else { return c[g] }
                let q = frame.basic(SIMD3(out[g * 3], out[g * 3 + 1], out[g * 3 + 2]))
                out[g * 3] = q.x; out[g * 3 + 1] = q.y; out[g * 3 + 2] = q.z
                c[g] = 0
            }
            return nil
        }.lazy.compactMap { $0 }.first
        if let missing {
            throw MeshReadError.invalidNastran(String(localized: "a grid is given in coordinate system \(missing), which isn’t defined."))
        }
        return frames
    }
}
