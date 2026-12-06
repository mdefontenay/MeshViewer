// Cylinder faces meshed from their borders' points (Lessons §3).
//
// On a cylinder, (u, v) = (angle around the axis, height) and the lines of constant u are straight,
// so a flat triangle with its corners on the surface strays from it only through its spread in u:
// by at most R (1 − cos(Δu / 2)). The faces' borders are discretized for their neighbors (the same
// edges), so their points are copied: no gap. A full band is zipped between its two circles in
// order of u; a single outline that never turns back along u (a u-monotone polygon) is cut by the
// linear-time sweep for monotone polygons. Either way no inner points, like OpenCASCADE's own
// result on these faces; a face any of whose triangles spreads beyond the deflection, or that isn't
// one of these, goes back to OpenCASCADE. Normals are the exact radial ones.

#include "CylinderStrips.hpp"

#include <BRep_Tool.hxx>
#include <Geom_ElementarySurface.hxx>
#include <OSD_Parallel.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Iterator.hxx>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace {

/// Whether an edge starts and ends at the same vertex (a whole circle).
bool isClosedEdge(const TopoDS_Edge &edge) {
    const TopoDS_TShape *first = nullptr;
    int count = 0;
    for (TopoDS_Iterator it(edge); it.More(); it.Next()) {
        const TopoDS_TShape *vertex = it.Value().TShape().get();
        if (count++ == 0) {
            first = vertex;
        } else if (vertex != first) {
            return false;
        }
    }
    return count >= 1;
}

uint32_t neighbor(const MCADShape &shape, const MCADCylinderFace &face, uint32_t border) {
    const MCADBorder &b = shape.borders[border];
    return b.face0 == face.face ? b.face1 : b.face0;
}

/// The face's description if it's a candidate (its neighbors not checked yet).
bool asCandidate(const MCADShape &shape, uint32_t s, uint32_t f, const std::vector<uint32_t> &borders,
                 MCADCylinderFace &candidate) {
    const TopoDS_Face &face = shape.faces[f];
    TopLoc_Location location;
    const occ::handle<Geom_Surface> &surface = BRep_Tool::Surface(face, location);
    if (surface.IsNull() || std::strcmp(surface->DynamicType()->Name(), "Geom_CylindricalSurface") != 0) return false;
    int wires = 0;
    for (TopoDS_Iterator it(face); it.More(); it.Next()) wires++;
    int edges = 0, seams = 0, closed = 0;
    for (TopExp_Explorer e(face, TopAbs_EDGE); e.More(); e.Next()) {
        const TopoDS_Edge &edge = TopoDS::Edge(e.Current());
        if (BRep_Tool::Degenerated(edge)) return false;
        if (BRep_Tool::IsClosed(edge, face)) {
            seams++;
            continue;
        }
        edges++;
        closed += isClosedEdge(edge) ? 1 : 0;
    }
    if (edges != int(borders.size())) return false; // every border is in the shape's list
    // A band: its circles and the seam in one outline, or the circles as two.
    bool band = edges == 2 && closed == 2 && seams > 0 && (wires == 1 || wires == 2);
    bool outline = seams == 0 && closed == 0 && wires == 1 && edges >= 3;
    if (!band && !outline) return false;
    for (uint32_t b : borders) {
        uint32_t other = shape.borders[b].face0 == f ? shape.borders[b].face1 : shape.borders[b].face0;
        if (other == MCADNoFace || other == f) return false;
    }
    // A cylinder is an elementary surface: its placement is the axis (the type was checked by name,
    // since the framework doesn't export the classes' type information).
    const gp_Ax3 &position = static_cast<const Geom_ElementarySurface *>(surface.get())->Position();
    const gp_Trsf &placement = location.Transformation();
    candidate = {s, f, borders, band, position.Location().Transformed(placement),
                 position.Direction().Transformed(placement), position.XDirection().Transformed(placement),
                 position.YDirection().Transformed(placement)};
    return true;
}

/// A point of a face's border with its cylinder parameters.
struct Point {
    gp_Pnt p;
    double u, v;
};

/// A border's points as its neighbor has them, shape coordinates; empty if it has none.
std::vector<gp_Pnt> borderPoints(const MCADDocument &document, const MCADCylinderFace &face, uint32_t border) {
    const MCADShape &shape = document.shapes[face.shape];
    const TopoDS_Face &other = shape.faces[neighbor(shape, face, border)];
    TopLoc_Location location;
    occ::handle<Poly_Triangulation> triangulation = BRep_Tool::Triangulation(other, location);
    if (triangulation.IsNull() || triangulation->NbTriangles() == 0) return {};
    const occ::handle<Poly_PolygonOnTriangulation> &polygon =
        BRep_Tool::PolygonOnTriangulation(shape.borders[border].edge, triangulation, other.Location());
    if (polygon.IsNull() || polygon->NbNodes() < 2) return {};
    std::vector<gp_Pnt> points;
    const gp_Trsf &placement = location.Transformation();
    for (int i = 1; i <= polygon->NbNodes(); i++) {
        points.push_back(triangulation->Node(polygon->Node(i)).Transformed(placement));
    }
    return points;
}

/// (u, v) along a closed loop of points, u unwrapped from the first.
std::vector<Point> parameters(const MCADCylinderFace &face, const std::vector<gp_Pnt> &points) {
    std::vector<Point> out;
    out.reserve(points.size());
    for (const gp_Pnt &p : points) {
        gp_XYZ d = p.XYZ() - face.origin.XYZ();
        double u = std::atan2(d.Dot(face.y.XYZ()), d.Dot(face.x.XYZ()));
        if (!out.empty()) u = out.back().u + std::remainder(u - out.back().u, 2 * M_PI);
        out.push_back({p, u, d.Dot(face.axis.XYZ())});
    }
    return out;
}

/// How far u turns once around a loop.
double turn(const std::vector<Point> &loop) {
    return loop.back().u + std::remainder(loop.front().u - loop.back().u, 2 * M_PI) - loop.front().u;
}

double orient2D(const Point &a, const Point &b, const Point &c) {
    return (b.u - a.u) * (c.v - a.v) - (c.u - a.u) * (b.v - a.v);
}

/// A full band: its two circles zipped in order of u, n + m triangles.
bool zipBand(const MCADDocument &document, const MCADCylinderFace &face, std::vector<Point> &nodes,
             std::vector<uint32_t> &triangles) {
    std::vector<Point> loops[2];
    for (int k = 0; k < 2; k++) {
        std::vector<gp_Pnt> points = borderPoints(document, face, face.borders[size_t(k)]);
        if (points.size() < 4 || points.front().Distance(points.back()) > 0) return false;
        points.pop_back(); // the last is the first again
        loops[k] = parameters(face, points);
        double t = turn(loops[k]);
        if (std::abs(std::abs(t) - 2 * M_PI) > 1e-6) return false;
        if (t < 0) std::reverse(loops[k].begin(), loops[k].end()); // then u increases
        for (size_t i = 1; i < loops[k].size(); i++) {
            if (!(loops[k][i].u > loops[k][i - 1].u)) return false;
        }
    }
    std::vector<Point> &a = loops[0], &b = loops[1];
    // b from its first point at or after a's first, its angles in [a₀, a₀ + 2π).
    size_t n = a.size(), m = b.size(), first = 0;
    double best = 1e300;
    for (size_t j = 0; j < m; j++) {
        double offset = b[j].u - a[0].u;
        offset -= 2 * M_PI * std::floor(offset / (2 * M_PI));
        if (offset < best) {
            best = offset;
            first = j;
        }
    }
    std::rotate(b.begin(), b.begin() + ptrdiff_t(first), b.end());
    double shift = a[0].u + best - b[0].u;
    for (size_t j = 0; j < m; j++) {
        b[j].u += shift;
        if (j > 0 && b[j].u < b[j - 1].u) b[j].u += 2 * M_PI; // past b's old start
    }
    nodes = a;
    nodes.insert(nodes.end(), b.begin(), b.end());
    auto aAngle = [&](size_t i) { return i < n ? a[i].u : a[i - n].u + 2 * M_PI; };
    auto bAngle = [&](size_t j) { return j < m ? b[j].u : b[j - m].u + 2 * M_PI; };
    size_t i = 0, j = 0;
    while (i < n || j < m) {
        if (j == m || (i < n && aAngle(i + 1) <= bAngle(j + 1))) {
            triangles.insert(triangles.end(), {uint32_t(i), uint32_t((i + 1) % n), uint32_t(n + j % m)});
            i++;
        } else {
            triangles.insert(triangles.end(), {uint32_t(i % n), uint32_t(n + (j + 1) % m), uint32_t(n + j % m)});
            j++;
        }
    }
    // Counterclockwise in (u, v), like OpenCASCADE's triangles: as built, with a below b.
    double vA = 0, vB = 0;
    for (const Point &p : a) vA += p.v;
    for (const Point &p : b) vB += p.v;
    if (vA / double(n) > vB / double(m)) {
        for (size_t t = 0; t < triangles.size(); t += 3) std::swap(triangles[t + 1], triangles[t + 2]);
    }
    return true;
}

/// One outline: its borders' polylines joined end to end, then the sweep for u-monotone polygons.
bool sweepOutline(const MCADDocument &document, const MCADCylinderFace &face, double tolerance,
                  std::vector<Point> &nodes, std::vector<uint32_t> &triangles) {
    std::vector<std::vector<gp_Pnt>> pieces;
    for (uint32_t border : face.borders) {
        pieces.push_back(borderPoints(document, face, border));
        if (pieces.back().empty()) return false;
    }
    // Chain the pieces: each starts where the last ended (either way round).
    std::vector<gp_Pnt> loop = pieces[0];
    std::vector<bool> used(pieces.size(), false);
    used[0] = true;
    for (size_t step = 1; step < pieces.size(); step++) {
        size_t next = 0;
        bool reversed = false;
        double nearest = 1e300;
        for (size_t k = 0; k < pieces.size(); k++) {
            if (used[k]) continue;
            double d0 = loop.back().Distance(pieces[k].front()), d1 = loop.back().Distance(pieces[k].back());
            if (std::min(d0, d1) < nearest) {
                nearest = std::min(d0, d1);
                next = k;
                reversed = d1 < d0;
            }
        }
        if (nearest > tolerance) return false;
        used[next] = true;
        std::vector<gp_Pnt> piece = pieces[next];
        if (reversed) std::reverse(piece.begin(), piece.end());
        loop.insert(loop.end(), piece.begin() + 1, piece.end());
    }
    if (loop.size() < 4 || loop.back().Distance(loop.front()) > tolerance) return false;
    loop.pop_back();
    std::vector<Point> polygon = parameters(face, loop);
    if (std::abs(turn(polygon)) > 1e-6) return false; // goes around the axis
    size_t n = polygon.size();
    double area = 0;
    for (size_t i = 0; i < n; i++) {
        const Point &p = polygon[i], &q = polygon[(i + 1) % n];
        area += p.u * q.v - q.u * p.v;
    }
    if (area < 0) std::reverse(polygon.begin(), polygon.end()); // counterclockwise: interior on the left
    area = std::abs(area) / 2;

    // Lowest and highest in (u, v); counterclockwise from the lowest is the lower chain.
    auto before = [&](size_t i, size_t j) {
        return polygon[i].u < polygon[j].u || (polygon[i].u == polygon[j].u && polygon[i].v < polygon[j].v);
    };
    size_t lo = 0, hi = 0;
    for (size_t i = 1; i < n; i++) {
        if (before(i, lo)) lo = i;
        if (before(hi, i)) hi = i;
    }
    std::vector<size_t> lower, upper;
    for (size_t i = lo; i != hi; i = (i + 1) % n) lower.push_back(i);
    lower.push_back(hi);
    for (size_t i = lo; i != hi; i = (i + n - 1) % n) upper.push_back(i);
    upper.push_back(hi);
    for (const std::vector<size_t> *chain : {&lower, &upper}) {
        for (size_t k = 1; k < chain->size(); k++) {
            if (!before((*chain)[k - 1], (*chain)[k])) return false; // turns back along u
        }
    }
    // Every point in sweep order, with its chain (0 lower, 1 upper; the ends are on both).
    std::vector<std::pair<size_t, int>> order;
    order.reserve(n);
    size_t a = 0, b = 1; // upper[0] is lo, already in through lower
    while (a < lower.size() || b + 1 < upper.size()) {
        if (b + 1 >= upper.size() || (a < lower.size() && before(lower[a], upper[b]))) {
            order.push_back({lower[a], 0});
            a++;
        } else {
            order.push_back({upper[b], 1});
            b++;
        }
    }
    nodes = polygon;
    auto add = [&](size_t p, size_t q, size_t r) {
        if (orient2D(polygon[p], polygon[q], polygon[r]) < 0) std::swap(q, r);
        triangles.insert(triangles.end(), {uint32_t(p), uint32_t(q), uint32_t(r)});
    };
    std::vector<std::pair<size_t, int>> stack = {order[0], order[1]};
    for (size_t j = 2; j + 1 < order.size(); j++) {
        auto [vertex, chain] = order[j];
        if (chain != stack.back().second) {
            for (size_t k = stack.size() - 1; k > 0; k--) add(vertex, stack[k].first, stack[k - 1].first);
            stack = {order[j - 1], order[j]};
        } else {
            auto last = stack.back();
            stack.pop_back();
            while (!stack.empty()) {
                double turn = orient2D(polygon[stack.back().first], polygon[last.first], polygon[vertex]);
                if (chain == 0 ? turn <= 0 : turn >= 0) break; // the diagonal would leave the polygon
                add(vertex, last.first, stack.back().first);
                last = stack.back();
                stack.pop_back();
            }
            stack.push_back(last);
            stack.push_back(order[j]);
        }
    }
    for (size_t k = stack.size() - 1; k > 0; k--) add(order.back().first, stack[k].first, stack[k - 1].first);

    // A simple polygon: the triangles cover its area exactly once.
    if (triangles.size() / 3 != n - 2) return false;
    double covered = 0;
    for (size_t t = 0; t < triangles.size(); t += 3) {
        covered += std::abs(orient2D(polygon[triangles[t]], polygon[triangles[t + 1]], polygon[triangles[t + 2]])) / 2;
    }
    return std::abs(covered - area) <= 1e-7 * area;
}

std::shared_ptr<MCADStrip> mesh(const MCADDocument &document, const MCADCylinderFace &face, double deflection) {
    std::vector<Point> nodes;
    std::vector<uint32_t> triangles;
    bool ok = face.band ? zipBand(document, face, nodes, triangles)
                        : sweepOutline(document, face, deflection, nodes, triangles);
    if (!ok || nodes.empty()) return nullptr;
    auto radial = [&](const gp_Pnt &p) {
        gp_XYZ d = p.XYZ() - face.origin.XYZ();
        return d - face.axis.XYZ() * d.Dot(face.axis.XYZ());
    };
    double radius = radial(nodes[0].p).Modulus();
    // Every triangle within the deflection: its spread in u (a band's wrap counted once).
    for (size_t t = 0; t < triangles.size(); t += 3) {
        double u[3];
        for (int c = 0; c < 3; c++) u[c] = nodes[triangles[t + size_t(c)]].u;
        for (int c = 1; c < 3; c++) u[c] = u[0] + std::remainder(u[c] - u[0], 2 * M_PI);
        double spread = std::max({u[0], u[1], u[2]}) - std::min({u[0], u[1], u[2]});
        if (radius * (1 - std::cos(spread / 2)) > deflection) return nullptr;
    }
    auto strip = std::make_shared<MCADStrip>();
    strip->positions.reserve(3 * nodes.size());
    strip->normals.reserve(3 * nodes.size());
    for (const Point &node : nodes) {
        strip->positions.insert(strip->positions.end(), {node.p.X(), node.p.Y(), node.p.Z()});
        gp_XYZ r = radial(node.p);
        double length = r.Modulus();
        if (length > 0) r /= length;
        strip->normals.insert(strip->normals.end(), {float(r.X()), float(r.Y()), float(r.Z())});
    }
    strip->triangles = std::move(triangles);
    return strip;
}

} // namespace

void MCADFindCylinderStrips(MCADDocument &document) {
    document.cylinderFaces.clear();
    for (uint32_t s = 0; s < document.shapes.size(); s++) {
        const MCADShape &shape = document.shapes[s];
        std::vector<std::vector<uint32_t>> bordersOf(shape.faces.size());
        for (uint32_t b = 0; b < shape.borders.size(); b++) {
            bordersOf[shape.borders[b].face0].push_back(b);
            if (shape.borders[b].face1 != MCADNoFace) bordersOf[shape.borders[b].face1].push_back(b);
        }
        std::vector<MCADCylinderFace> found;
        std::vector<bool> chosen(shape.faces.size(), false);
        for (uint32_t f = 0; f < shape.faces.size(); f++) {
            MCADCylinderFace candidate;
            if (asCandidate(shape, s, f, bordersOf[f], candidate)) {
                found.push_back(candidate);
                chosen[f] = true;
            }
        }
        // Two candidates side by side would leave their border to nobody: keep neither.
        bool changed = true;
        while (changed) {
            changed = false;
            for (const MCADCylinderFace &face : found) {
                if (!chosen[face.face]) continue;
                for (uint32_t b : face.borders) {
                    uint32_t other = neighbor(shape, face, b);
                    if (chosen[other]) {
                        chosen[face.face] = chosen[other] = false;
                        changed = true;
                    }
                }
            }
        }
        for (const MCADCylinderFace &face : found) {
            if (chosen[face.face]) document.cylinderFaces.push_back(face);
        }
    }
    document.cylinderFacesFound = true;
}

std::unordered_set<const TopoDS_TShape *> MCADCylinderStripFaces(const MCADDocument &document) {
    std::unordered_set<const TopoDS_TShape *> faces;
    for (const MCADCylinderFace &face : document.cylinderFaces) {
        faces.insert(document.shapes[face.shape].faces[face.face].TShape().get());
    }
    return faces;
}

std::vector<TopoDS_Face> MCADMeshCylinderStrips(MCADDocument &document, double deflection) {
    std::vector<size_t> firstFace(document.shapes.size() + 1, 0);
    for (size_t s = 0; s < document.shapes.size(); s++) firstFace[s + 1] = firstFace[s] + document.shapes[s].faces.size();
    document.faceStrips.assign(firstFace.back(), nullptr);
    const std::vector<MCADCylinderFace> &faces = document.cylinderFaces;
    std::vector<std::shared_ptr<MCADStrip>> strips(faces.size());
    OSD_Parallel::For(0, int(faces.size()), [&](int k) {
        strips[size_t(k)] = mesh(document, faces[size_t(k)], deflection);
    });
    std::vector<TopoDS_Face> failed;
    for (size_t k = 0; k < faces.size(); k++) {
        if (strips[k]) {
            document.faceStrips[firstFace[faces[k].shape] + faces[k].face] = strips[k];
        } else {
            failed.push_back(document.shapes[faces[k].shape].faces[faces[k].face]);
        }
    }
    return failed;
}
