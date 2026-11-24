// Private to MeshCADBridge: the document behind the C API.

#pragma once

#include "MeshCADBridge.h"

#include <Message_ProgressIndicator.hxx>
#include <Message_ProgressScope.hxx>
#include <Poly_PolygonOnTriangulation.hxx>
#include <Poly_Triangulation.hxx>
#include <TopoDS_Edge.hxx>
#include <TopoDS_Face.hxx>
#include <TopoDS_Shape.hxx>
#include <gp_Trsf.hxx>

#include <cstdint>
#include <string>
#include <string>
#include <vector>

constexpr uint32_t MCADNoFace = UINT32_MAX;

/// A border between faces of one shape: an edge that isn't a seam (a seam borders the same face
/// on both sides) and isn't degenerate (a cone's apex).
struct MCADBorder {
    TopoDS_Edge edge;  ///< as found in `face0`, for its polygon on that face's triangulation
    uint32_t face0;    ///< index in the shape's faces
    uint32_t face1;    ///< or MCADNoFace on an open border
};

/// Geometry stored once, in its own coordinates.
struct MCADShape {
    std::vector<TopoDS_Face> faces; ///< with their locations relative to the shape
    std::vector<MCADBorder> borders;
    TopoDS_Shape base;  ///< the solid, or the product for loose faces
    bool isSolid;
};

/// One placed copy of a shape.
struct MCADPart {
    std::string name;
    uint32_t shape;
    gp_Trsf placement;
    uint32_t assembly;  ///< or MCADNoAssembly at the top
};

/// An assembly of the file, as the parts list shows it.
struct MCADAssembly {
    std::string name;
    uint32_t parent;    ///< or MCADNoAssembly at the top
};

/// One face's triangles after meshing, and where they go in the output arrays.
struct MCADFaceMesh {
    occ::handle<Poly_Triangulation> triangulation; ///< null if OpenCASCADE couldn't mesh the face
    gp_Trsf transform;  ///< face → shape coordinates
    bool reversed;
    uint32_t face;      ///< global face number
    size_t firstNode;
    size_t firstTriangle;
};

/// One border's polyline after meshing.
struct MCADBorderMesh {
    occ::handle<Poly_PolygonOnTriangulation> polygon; ///< node numbers in face0's triangulation
    size_t nodeBase;    ///< face0's first node, minus 1 (OpenCASCADE counts from 1)
    uint32_t face0, face1; ///< global face numbers
    size_t firstSegment;
};

struct MCADDocument {
    /// The file's length unit as OpenCASCADE names it ("mm", "INCH"); empty if it has none.
    /// The geometry is in millimeters whatever it is.
    std::string lengthUnit;
    std::vector<MCADPart> parts;
    std::vector<MCADAssembly> assemblies;
    std::vector<MCADShape> shapes;
    /// Each product's shape once, without its placement: meshing these meshes every face once
    /// (a face's triangles are stored on the face, shared by all its copies).
    std::vector<TopoDS_Shape> meshRoots;

    // After MCADMesh.
    std::vector<MCADFaceMesh> faceMeshes;     ///< one per face, in face order
    std::vector<MCADBorderMesh> borderMeshes;
    std::vector<uint32_t> faceFirstTriangle, shapeFirstFace, shapeFirstNode, shapeFirstTriangle, shapeFirstBorder;
    size_t nodeCount = 0;
    size_t triangleCount = 0;
    size_t borderSegmentCount = 0;

    size_t faceCount() const {
        size_t count = 0;
        for (const MCADShape &shape : shapes) count += shape.faces.size();
        return count;
    }
};

/// Reports OpenCASCADE's progress as base + span × fraction, and asks Swift about cancellation.
class MCADProgress : public Message_ProgressIndicator {
public:
    MCADProgress(MCADCallbacks callbacks, double base, double span)
        : callbacks(callbacks), base(base), span(span) {}

    void Show(const Message_ProgressScope &, const bool) override {
        if (callbacks.progress) {
            callbacks.progress(callbacks.context, base + span * GetPosition());
        }
    }

    bool UserBreak() override {
        return callbacks.isCancelled && callbacks.isCancelled(callbacks.context);
    }

private:
    MCADCallbacks callbacks;
    double base;
    double span;
};

inline void MCADReport(MCADCallbacks callbacks, double fraction) {
    if (callbacks.progress) {
        callbacks.progress(callbacks.context, fraction);
    }
}

inline bool MCADIsCancelled(MCADCallbacks callbacks) {
    return callbacks.isCancelled && callbacks.isCancelled(callbacks.context);
}
