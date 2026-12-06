// Mesh quality for tests (MCADCheckMesh): deviation from the surfaces and gaps between faces.

#include "CylinderStrips.hpp"

#include <BRep_Tool.hxx>
#include <Geom_Surface.hxx>
#include <OSD_Parallel.hxx>
#include <Standard_Failure.hxx>

#include <algorithm>
#include <cmath>

namespace {

struct FaceRef {
    const TopoDS_Face *face;
    occ::handle<Poly_Triangulation> triangulation;
};

/// The distances between a face's flat triangles and its surface, at each triangle's center and
/// edge midpoints (the same (u, v) on both).
void deviation(const FaceRef &ref, std::vector<float> &out) {
    TopLoc_Location location;
    const occ::handle<Geom_Surface> &surface = BRep_Tool::Surface(*ref.face, location);
    const Poly_Triangulation &t = *ref.triangulation;
    static const double weights[4][3] = {{1.0 / 3, 1.0 / 3, 1.0 / 3}, {0.5, 0.5, 0}, {0, 0.5, 0.5}, {0.5, 0, 0.5}};
    for (int k = 1; k <= t.NbTriangles(); k++) {
        int n[3];
        t.Triangle(k).Get(n[0], n[1], n[2]);
        for (const auto &w : weights) {
            gp_XYZ flat(0, 0, 0);
            gp_XY uv(0, 0);
            for (int c = 0; c < 3; c++) {
                flat += w[c] * t.Node(n[c]).XYZ();
                uv += w[c] * t.UVNode(n[c]).XY();
            }
            out.push_back(float(surface->EvalD0(uv.X(), uv.Y()).XYZ().Subtracted(flat).Modulus()));
        }
    }
}

} // namespace

extern "C" MCADMeshCheck MCADCheckMesh(const MCADDocument *document) {
    MCADMeshCheck check{};
    check.deflection = document->meshDeflection;
    try {
        std::vector<FaceRef> faces;
        for (const MCADShape &shape : document->shapes) {
            for (const TopoDS_Face &face : shape.faces) {
                TopLoc_Location location;
                occ::handle<Poly_Triangulation> triangulation = BRep_Tool::Triangulation(face, location);
                if (triangulation.IsNull() || triangulation->NbTriangles() == 0) continue;
                if (!triangulation->HasUVNodes()) {
                    check.facesWithoutUV++;
                    continue;
                }
                faces.push_back({&face, triangulation});
            }
        }
        std::vector<size_t> firstFace(document->shapes.size() + 1, 0);
        for (size_t s = 0; s < document->shapes.size(); s++) firstFace[s + 1] = firstFace[s] + document->shapes[s].faces.size();
        std::vector<std::vector<float>> distances(faces.size());
        OSD_Parallel::For(0, int(faces.size()), [&](int i) { deviation(faces[size_t(i)], distances[size_t(i)]); });
        std::vector<float> all;
        for (const auto &d : distances) all.insert(all.end(), d.begin(), d.end());
        // Strips: the distance to the cylinder (from the axis, minus the radius at the nodes).
        for (const MCADCylinderFace &band : document->cylinderFaces) {
            size_t f = firstFace[band.shape] + band.face;
            if (f >= document->faceStrips.size() || !document->faceStrips[f]) continue;
            const MCADStrip &strip = *document->faceStrips[f];
            check.cylinderStrips++;
            check.cylinderStripTriangles += strip.triangleCount();
            auto radial = [&](const gp_XYZ &p) {
                gp_XYZ d = p - band.origin.XYZ();
                return (d - band.axis.XYZ() * d.Dot(band.axis.XYZ())).Modulus();
            };
            auto node = [&](uint32_t k) { return gp_XYZ(strip.positions[3 * k], strip.positions[3 * k + 1], strip.positions[3 * k + 2]); };
            double radius = radial(node(0));
            static const double weights[4][3] = {{1.0 / 3, 1.0 / 3, 1.0 / 3}, {0.5, 0.5, 0}, {0, 0.5, 0.5}, {0.5, 0, 0.5}};
            for (size_t t = 0; t < strip.triangleCount(); t++) {
                for (const auto &w : weights) {
                    gp_XYZ p(0, 0, 0);
                    for (int c = 0; c < 3; c++) p += w[c] * node(strip.triangles[3 * t + size_t(c)]);
                    all.push_back(float(std::abs(radial(p) - radius)));
                }
            }
        }
        if (!all.empty()) {
            double sum = 0;
            size_t over = 0;
            for (float d : all) {
                sum += d;
                check.maxDeviation = std::max(check.maxDeviation, double(d));
                if (d > check.deflection) over++;
            }
            check.meanDeviation = sum / double(all.size());
            check.shareOverDeflection = double(over) / double(all.size());
            auto k = all.begin() + ptrdiff_t(double(all.size() - 1) * 0.999);
            std::nth_element(all.begin(), k, all.end());
            check.deviation999 = *k;
        }
        check.maxDeviationRatio = check.deflection > 0 ? check.maxDeviation / check.deflection : 0;

        for (const MCADCylinderFace &cylinder : document->cylinderFaces) {
            const MCADShape &shape = document->shapes[cylinder.shape];
            auto radial = [&](const gp_XYZ &p) {
                gp_XYZ d = p - cylinder.origin.XYZ();
                return d - cylinder.axis.XYZ() * d.Dot(cylinder.axis.XYZ());
            };
            size_t f = firstFace[cylinder.shape] + cylinder.face;
            if (f < document->faceStrips.size() && document->faceStrips[f]) {
                // Strips: every neighbor's point on their borders is one of the strip's.
                const MCADStrip &strip = *document->faceStrips[f];
                for (uint32_t b : cylinder.borders) {
                    const MCADBorder &border = shape.borders[b];
                    const TopoDS_Face &other = shape.faces[border.face0 == cylinder.face ? border.face1 : border.face0];
                    TopLoc_Location l;
                    occ::handle<Poly_Triangulation> t = BRep_Tool::Triangulation(other, l);
                    if (t.IsNull()) continue;
                    occ::handle<Poly_PolygonOnTriangulation> polygon = BRep_Tool::PolygonOnTriangulation(border.edge, t, other.Location());
                    if (polygon.IsNull()) continue;
                    for (int k = 1; k <= polygon->NbNodes(); k++) {
                        gp_Pnt p = t->Node(polygon->Node(k)).Transformed(l.Transformation());
                        double nearest = 1e300;
                        for (size_t i = 0; i < strip.nodeCount() && nearest > 0; i++) {
                            nearest = std::min(nearest, p.Distance(gp_Pnt(strip.positions[3 * i], strip.positions[3 * i + 1], strip.positions[3 * i + 2])));
                        }
                        check.maxStripGap = std::max(check.maxStripGap, nearest);
                    }
                }
                continue;
            }
            // OpenCASCADE's normals on the same faces, against the exact ones.
            TopLoc_Location l;
            occ::handle<Poly_Triangulation> t = BRep_Tool::Triangulation(shape.faces[cylinder.face], l);
            if (t.IsNull() || !t->HasNormals()) continue;
            for (int k = 1; k <= t->NbNodes(); k++) {
                gp_XYZ exact = radial(t->Node(k).Transformed(l.Transformation()).XYZ());
                gp_XYZ normal = t->Normal(k).Transformed(l.Transformation()).XYZ();
                if (exact.Modulus() == 0) continue;
                double cosine = std::abs(exact.Normalized().Dot(normal.Normalized()));
                check.maxCylinderNormalError = std::max(check.maxCylinderNormalError, std::acos(std::min(cosine, 1.0)) * 180 / M_PI);
            }
        }

        // Borders: both faces' nodes along the edge, in shape coordinates.
        for (const MCADShape &shape : document->shapes) {
            for (const MCADBorder &border : shape.borders) {
                if (border.face1 == MCADNoFace) continue;
                const TopoDS_Face &f0 = shape.faces[border.face0], &f1 = shape.faces[border.face1];
                TopLoc_Location l0, l1;
                occ::handle<Poly_Triangulation> t0 = BRep_Tool::Triangulation(f0, l0), t1 = BRep_Tool::Triangulation(f1, l1);
                if (t0.IsNull() || t1.IsNull()) continue;
                check.bordersCompared++;
                occ::handle<Poly_PolygonOnTriangulation> p0 = BRep_Tool::PolygonOnTriangulation(border.edge, t0, f0.Location());
                occ::handle<Poly_PolygonOnTriangulation> p1 = BRep_Tool::PolygonOnTriangulation(border.edge, t1, f1.Location());
                if (p0.IsNull() || p1.IsNull() || p0->NbNodes() != p1->NbNodes()) {
                    check.bordersMismatched++;
                    continue;
                }
                const gp_Trsf &m0 = l0.Transformation(), &m1 = l1.Transformation();
                int n = p0->NbNodes();
                double forward = 0, backward = 0;
                for (int k = 1; k <= n; k++) {
                    gp_Pnt a = t0->Node(p0->Node(k)).Transformed(m0);
                    forward = std::max(forward, a.Distance(t1->Node(p1->Node(k)).Transformed(m1)));
                    backward = std::max(backward, a.Distance(t1->Node(p1->Node(n + 1 - k)).Transformed(m1)));
                }
                check.maxBorderGap = std::max(check.maxBorderGap, std::min(forward, backward));
            }
        }
    } catch (...) {
    }
    return check;
}
