// Meshing with OpenCASCADE's own triangles (Lessons §3), exact normals, and copying out.

#include "CylinderStrips.hpp"

#include <BRepBndLib.hxx>
#include <BRepLib_ToolTriangulatedShape.hxx>
#include <BRepMesh_Context.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <Bnd_Box.hxx>
#include <IMeshTools_Parameters.hxx>
#include <OSD_Parallel.hxx>
#include <Standard_Failure.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS_Compound.hxx>

#include <cmath>
#include <unordered_set>

namespace {

/// Lays out the new triangles: where each face's nodes and triangles, and each border's
/// segments, go in the output arrays. Faces OpenCASCADE couldn't mesh keep their number, with
/// no triangles.
void layOut(MCADDocument &document) {
    document.faceMeshes.clear();
    document.borderMeshes.clear();
    document.faceFirstTriangle.clear();
    document.shapeFirstFace.clear();
    document.shapeFirstNode.clear();
    document.shapeFirstTriangle.clear();
    document.shapeFirstBorder.clear();
    size_t nodes = 0, triangles = 0, segments = 0;
    uint32_t face = 0;
    for (const MCADShape &shape : document.shapes) {
        document.shapeFirstFace.push_back(face);
        document.shapeFirstNode.push_back(uint32_t(nodes));
        document.shapeFirstTriangle.push_back(uint32_t(triangles));
        document.shapeFirstBorder.push_back(uint32_t(segments));
        uint32_t shapeFirstFace = face;
        for (const TopoDS_Face &f : shape.faces) {
            document.faceFirstTriangle.push_back(uint32_t(triangles));
            bool reversed = f.Orientation() == TopAbs_REVERSED;
            if (face < document.faceStrips.size() && document.faceStrips[face]) {
                // A cylinder face's own triangles, already in shape coordinates.
                const std::shared_ptr<const MCADStrip> &strip = document.faceStrips[face];
                document.faceMeshes.push_back({nullptr, strip, gp_Trsf(), reversed, face, nodes, triangles});
                nodes += strip->nodeCount();
                triangles += strip->triangleCount();
                face++;
                continue;
            }
            TopLoc_Location location;
            occ::handle<Poly_Triangulation> triangulation = BRep_Tool::Triangulation(f, location);
            if (!triangulation.IsNull() && triangulation->NbTriangles() == 0) triangulation.Nullify();
            document.faceMeshes.push_back({triangulation, nullptr, location.Transformation(), reversed, face, nodes, triangles});
            if (!triangulation.IsNull()) {
                nodes += size_t(triangulation->NbNodes());
                triangles += size_t(triangulation->NbTriangles());
            }
            face++;
        }
        for (const MCADBorder &border : shape.borders) {
            // On face0's triangulation, or face1's when face0 is a cylinder strip (it has no
            // polygons; its points there are copies of face1's).
            uint32_t on = border.face0;
            if (document.faceMeshes[shapeFirstFace + on].triangulation.IsNull() && border.face1 != MCADNoFace) on = border.face1;
            const MCADFaceMesh &mesh = document.faceMeshes[shapeFirstFace + on];
            if (mesh.triangulation.IsNull()) continue;
            const occ::handle<Poly_PolygonOnTriangulation> &polygon = BRep_Tool::PolygonOnTriangulation(
                border.edge, mesh.triangulation, shape.faces[on].Location());
            if (polygon.IsNull() || polygon->NbNodes() < 2) continue;
            document.borderMeshes.push_back({polygon, mesh.firstNode - 1, shapeFirstFace + border.face0,
                                             border.face1 == MCADNoFace ? MCADNoFace : shapeFirstFace + border.face1,
                                             segments});
            segments += size_t(polygon->NbNodes() - 1);
        }
    }
    document.faceFirstTriangle.push_back(uint32_t(triangles));
    document.shapeFirstFace.push_back(face);
    document.shapeFirstNode.push_back(uint32_t(nodes));
    document.shapeFirstTriangle.push_back(uint32_t(triangles));
    document.shapeFirstBorder.push_back(uint32_t(segments));
    document.nodeCount = nodes;
    document.triangleCount = triangles;
    document.borderSegmentCount = segments;
}

/// The surface's normals follow its parameterization, not necessarily the face's side: turns a
/// face's normals to agree with its (already oriented) triangles, using the largest one.
void orientNormals(const MCADFaceMesh &face, int nodeCount, int triangleCount, const MCADMeshArrays &arrays) {
    const uint32_t *corners = arrays.corners + face.firstTriangle * 3;
    const double *positions = arrays.positions;
    double best = 0, agreement = 0;
    for (int t = 0; t < triangleCount; t++) {
        const double *pa = positions + corners[3 * t] * 3, *pb = positions + corners[3 * t + 1] * 3,
                     *pc = positions + corners[3 * t + 2] * 3;
        double u[3] = {pb[0] - pa[0], pb[1] - pa[1], pb[2] - pa[2]};
        double v[3] = {pc[0] - pa[0], pc[1] - pa[1], pc[2] - pa[2]};
        double g[3] = {u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]};
        double area = g[0] * g[0] + g[1] * g[1] + g[2] * g[2];
        if (area <= best) continue;
        best = area;
        agreement = 0;
        for (int k = 0; k < 3; k++) {
            const float *m = arrays.normals + corners[3 * t + k] * 3;
            agreement += g[0] * m[0] + g[1] * m[1] + g[2] * m[2];
        }
    }
    if (agreement < 0) {
        float *m = arrays.normals + face.firstNode * 3;
        for (int k = 0; k < nodeCount * 3; k++) m[k] = -m[k];
    }
}

/// A cylinder face's strip: its nodes are already in shape coordinates.
void copyStrip(const MCADFaceMesh &face, const MCADStrip &strip, const MCADMeshArrays &arrays) {
    std::copy(strip.positions.begin(), strip.positions.end(), arrays.positions + face.firstNode * 3);
    std::copy(strip.normals.begin(), strip.normals.end(), arrays.normals + face.firstNode * 3);
    uint32_t *c = arrays.corners + face.firstTriangle * 3;
    uint32_t base = uint32_t(face.firstNode);
    for (size_t t = 0; t < strip.triangleCount(); t++) {
        uint32_t a = strip.triangles[3 * t], b = strip.triangles[3 * t + 1], d = strip.triangles[3 * t + 2];
        if (face.reversed) std::swap(b, d);
        *c++ = base + a;
        *c++ = base + b;
        *c++ = base + d;
        arrays.triangleFaces[face.firstTriangle + t] = face.face;
    }
}

} // namespace

void MCADFinishMesh(MCADDocument &document) {
    // Exact normals from the surfaces, once per triangulation (shared by every copy of a face).
    std::vector<std::pair<TopoDS_Face, occ::handle<Poly_Triangulation>>> toNormal;
    std::unordered_set<const Poly_Triangulation *> seen;
    size_t global = 0;
    for (const MCADShape &shape : document.shapes) {
        for (const TopoDS_Face &face : shape.faces) {
            if (global < document.faceStrips.size() && document.faceStrips[global++]) continue;
            TopLoc_Location location;
            const occ::handle<Poly_Triangulation> &triangulation = BRep_Tool::Triangulation(face, location);
            if (!triangulation.IsNull() && seen.insert(triangulation.get()).second) {
                toNormal.emplace_back(face, triangulation);
            }
        }
    }
    OSD_Parallel::For(0, int(toNormal.size()), [&](int i) {
        BRepLib_ToolTriangulatedShape::ComputeNormals(toNormal[size_t(i)].first, toNormal[size_t(i)].second);
    });

    layOut(document);
}

double MCADMeshDiagonal(MCADDocument &document, const TopoDS_Shape &all) {
    if (document.meshDiagonal < 0) {
        Bnd_Box box;
        BRepBndLib::Add(all, box, false);
        if (box.IsVoid()) return -1;
        document.meshDiagonal = std::sqrt(box.SquareExtent());
    }
    return document.meshDiagonal;
}

extern "C" void MCADSetCylinderStrips(MCADDocument *document, bool strips) {
    document->cylinderStrips = strips;
}

extern "C" MCADStatus MCADMesh(MCADDocument *document, double linearDeflection, double angularDeflection,
                               MCADCallbacks callbacks) {
    try {
        TopoDS_Compound all;
        BRep_Builder builder;
        builder.MakeCompound(all);
        for (const TopoDS_Shape &root : document->meshRoots) {
            builder.Add(all, root);
        }
        if (!document->cylinderFacesFound) {
            MCADFindCylinderStrips(*document);
        }
        bool strips = document->cylinderStrips && !document->cylinderFaces.empty();
        document->faceStrips.clear();

        // An absolute deflection from the model size: the same quality whatever the file's units.
        double diagonal = MCADMeshDiagonal(*document, all);
        if (diagonal < 0) {
            return MCADStatusNoGeometry;
        }

        IMeshTools_Parameters parameters;
        parameters.Deflection = linearDeflection * diagonal;
        document->meshDeflection = parameters.Deflection;
        parameters.Angle = angularDeflection;
        parameters.InParallel = true;
        parameters.AllowQualityDecrease = true; // a coarser level replaces the finer triangles
        occ::handle<MCADProgress> progress = new MCADProgress(callbacks, 0, 0.9);
        // Cylinder faces meshed from their borders are left out (they follow), so every other
        // face goes on its own.
        TopoDS_Compound meshed = all;
        if (strips) {
            std::unordered_set<const TopoDS_TShape *> cylinders = MCADCylinderStripFaces(*document);
            builder.MakeCompound(meshed);
            for (TopExp_Explorer e(all, TopAbs_FACE); e.More(); e.Next()) {
                if (!cylinders.count(e.Current().TShape().get())) builder.Add(meshed, e.Current());
            }
        }
        BRepMesh_IncrementalMesh mesher;
        mesher.SetShape(meshed);
        mesher.ChangeParameters() = parameters;
        // Delabella: 1.0 s instead of 1.65 s with the default Watson triangulator (Lessons §3).
        mesher.Perform(new BRepMesh_Context(IMeshTools_MeshAlgoType_Delabella), progress->Start());
        if (MCADIsCancelled(callbacks)) {
            return MCADStatusCancelled;
        }
        if (strips) {
            // A cylinder face that isn't simple enough (or whose neighbor has no triangles) goes
            // to OpenCASCADE after all.
            std::vector<TopoDS_Face> failed = MCADMeshCylinderStrips(*document, parameters.Deflection);
            if (!failed.empty()) {
                TopoDS_Compound rest;
                builder.MakeCompound(rest);
                for (const TopoDS_Face &face : failed) builder.Add(rest, face);
                BRepMesh_IncrementalMesh again;
                again.SetShape(rest);
                again.ChangeParameters() = parameters;
                again.Perform(new BRepMesh_Context(IMeshTools_MeshAlgoType_Delabella), Message_ProgressRange());
            }
        }

        MCADFinishMesh(*document);
        MCADReport(callbacks, 0.95);
        if (document->triangleCount == 0) {
            return MCADStatusMeshingFailed;
        }
        return MCADStatusOK;
    } catch (const Standard_Failure &) {
        return MCADStatusMeshingFailed;
    } catch (...) {
        return MCADStatusMeshingFailed;
    }
}

extern "C" void MCADCopyMesh(const MCADDocument *document, MCADMeshArrays arrays) {
    const std::vector<MCADFaceMesh> &faces = document->faceMeshes;
    OSD_Parallel::For(0, int(faces.size()), [&](int i) {
        const MCADFaceMesh &face = faces[size_t(i)];
        if (face.strip) {
            copyStrip(face, *face.strip, arrays);
            orientNormals(face, int(face.strip->nodeCount()), int(face.strip->triangleCount()), arrays);
            return;
        }
        if (face.triangulation.IsNull()) return;
        const Poly_Triangulation &triangulation = *face.triangulation;
        int nodeCount = triangulation.NbNodes();
        double *p = arrays.positions + face.firstNode * 3;
        float *n = arrays.normals + face.firstNode * 3;
        for (int k = 1; k <= nodeCount; k++) {
            gp_Pnt point = triangulation.Node(k).Transformed(face.transform);
            *p++ = point.X();
            *p++ = point.Y();
            *p++ = point.Z();
            gp_Dir normal = triangulation.HasNormals() ? triangulation.Normal(k).Transformed(face.transform) : gp_Dir(0, 0, 1);
            *n++ = float(normal.X());
            *n++ = float(normal.Y());
            *n++ = float(normal.Z());
        }
        uint32_t *c = arrays.corners + face.firstTriangle * 3;
        uint32_t base = uint32_t(face.firstNode) - 1; // OpenCASCADE counts from 1
        for (int t = 1; t <= triangulation.NbTriangles(); t++) {
            int a, b, d;
            triangulation.Triangle(t).Get(a, b, d);
            if (face.reversed) {
                std::swap(b, d);
            }
            *c++ = base + uint32_t(a);
            *c++ = base + uint32_t(b);
            *c++ = base + uint32_t(d);
            arrays.triangleFaces[face.firstTriangle + size_t(t - 1)] = face.face;
        }
        orientNormals(face, nodeCount, triangulation.NbTriangles(), arrays);
    });

    const std::vector<MCADBorderMesh> &borders = document->borderMeshes;
    OSD_Parallel::For(0, int(borders.size()), [&](int i) {
        const MCADBorderMesh &border = borders[size_t(i)];
        const NCollection_Array1<int> &nodes = border.polygon->Nodes();
        uint32_t *out = arrays.borderNodes + border.firstSegment * 2;
        uint32_t *outFaces = arrays.borderFaces + border.firstSegment * 2;
        for (int k = nodes.Lower(); k < nodes.Upper(); k++) {
            *out++ = uint32_t(border.nodeBase + size_t(nodes(k)));
            *out++ = uint32_t(border.nodeBase + size_t(nodes(k + 1)));
            *outFaces++ = border.face0;
            *outFaces++ = border.face1;
        }
    });

    std::copy(document->faceFirstTriangle.begin(), document->faceFirstTriangle.end(), arrays.faceFirstTriangle);
    std::copy(document->shapeFirstFace.begin(), document->shapeFirstFace.end(), arrays.shapeFirstFace);
    std::copy(document->shapeFirstNode.begin(), document->shapeFirstNode.end(), arrays.shapeFirstNode);
    std::copy(document->shapeFirstTriangle.begin(), document->shapeFirstTriangle.end(), arrays.shapeFirstTriangle);
    std::copy(document->shapeFirstBorder.begin(), document->shapeFirstBorder.end(), arrays.shapeFirstBorder);
}
