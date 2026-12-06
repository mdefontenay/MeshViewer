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
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

constexpr uint32_t MCADNoFace = UINT32_MAX;

/// STEP translation reads and writes global settings (Interface_Static), so files are read and
/// written one at a time (their solids repaired in parallel). Meshing runs concurrently.
std::mutex &MCADTranslationMutex();

/// OpenCASCADE prints its messages to the console by default.
void MCADSilenceMessages();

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
    /// The faces' names from the file, in `faces` order; empty when the file names none (or the
    /// repaired solid has other faces than the translated one, so the names can't be matched).
    std::vector<std::string> faceNames;
};

/// What a part has beyond its geometry, read only when asked (`MCADReadSTEP`'s `extras`).
struct MCADPartExtras {
    bool hasColor = false;
    float color[4] = {0, 0, 0, 1};  ///< sRGB, alpha = opacity
    bool hidden = false;            ///< hidden in the CAD program (style or layers)
    int32_t material = -1;          ///< index in the document's materials
    std::string layer, partNumber, productName, description;
    uint64_t instanceKey = 0;       ///< same product and solid: same key
    uint32_t repeats = 1;           ///< parts with the same key
};

struct MCADMaterialInfo {
    std::string name, description;
    double density = 0;             ///< kg/m³
};

struct MCADSavedView {
    std::string name;
    double direction[3] = {0, 0, -1}, up[3] = {0, 1, 0};
};

/// One placed copy of a shape.
struct MCADPart {
    std::string name;
    uint32_t shape;
    gp_Trsf placement;
    uint32_t assembly;  ///< or MCADNoAssembly at the top
    MCADPartExtras extras;
};

/// An assembly of the file, as the parts list shows it.
struct MCADAssembly {
    std::string name;
    uint32_t parent;    ///< or MCADNoAssembly at the top
};

/// A cylinder face meshed from its borders' points rather than by OpenCASCADE, whose Watson
/// triangulator (it takes cylinders even with Delabella) spent 10 s of the nose cone's 11 s Very
/// Fine meshing on one such face, on one core (Lessons §3). Either a full band (two whole circles,
/// the rest seams) or one outline without seams; every border shared with another face.
struct MCADCylinderFace {
    uint32_t shape, face;          ///< the face's index in its shape
    std::vector<uint32_t> borders; ///< indices in the shape's borders
    bool band;
    gp_Pnt origin;                 ///< the cylinder's axis and reference directions, shape coordinates
    gp_Dir axis, x, y;
};

/// A cylinder face's triangles: its own nodes (copies of its borders' points, shape coordinates),
/// radial normals, and triangles counted from 0, wound like OpenCASCADE's (counterclockwise in u, v).
struct MCADStrip {
    std::vector<double> positions;
    std::vector<float> normals;
    std::vector<uint32_t> triangles;
    size_t nodeCount() const { return positions.size() / 3; }
    size_t triangleCount() const { return triangles.size() / 3; }
};

/// One face's triangles after meshing, and where they go in the output arrays.
struct MCADFaceMesh {
    occ::handle<Poly_Triangulation> triangulation; ///< null if OpenCASCADE couldn't mesh the face
    std::shared_ptr<const MCADStrip> strip; ///< a cylinder face's, instead of a triangulation
    gp_Trsf transform;  ///< face → shape coordinates
    bool reversed;
    uint32_t face;      ///< global face number
    size_t firstNode;
    size_t firstTriangle;
};

/// One border's polyline after meshing.
struct MCADBorderMesh {
    occ::handle<Poly_PolygonOnTriangulation> polygon; ///< node numbers in face0's triangulation
    size_t nodeBase;    ///< the polygon's face's first node, minus 1 (OpenCASCADE counts from 1): face0's, or face1's when face0 is a strip
    uint32_t face0, face1; ///< global face numbers
    size_t firstSegment;
};

struct MCADDocument {
    /// The file's length unit as OpenCASCADE names it ("mm", "INCH"); empty if it has none.
    /// The geometry is in millimeters whatever it is.
    std::string lengthUnit;
    /// Header and product data, when extras were read: [key, value] pairs for the file info.
    std::vector<std::pair<std::string, std::string>> metadata;
    std::vector<MCADMaterialInfo> materials;
    std::vector<MCADSavedView> views;
    bool hasExtras = false;
    MCADTranslation translation;
    std::vector<MCADPart> parts;
    std::vector<MCADAssembly> assemblies;
    std::vector<MCADShape> shapes;
    /// Each product's shape once, without its placement: meshing these meshes every face once
    /// (a face's triangles are stored on the face, shared by all its copies).
    std::vector<TopoDS_Shape> meshRoots;
    /// The meshed shapes' bounding-box diagonal (deflections are relative to it); worked out on the
    /// first MCADMesh only, since the shapes don't change. Negative: not yet.
    double meshDiagonal = -1;
    /// The last MCADMesh's absolute linear deflection (model units), for MCADCheckMesh.
    double meshDeflection = 0;
    /// Cylinder faces from their borders' points (MCADCylinderFace; false: OpenCASCADE meshes
    /// them too, tests compare both). Found on the first MCADMesh (the topology doesn't change);
    /// after each MCADMesh, their triangles by global face number (null: meshed by OpenCASCADE).
    bool cylinderStrips = true;
    bool cylinderFacesFound = false;
    std::vector<MCADCylinderFace> cylinderFaces;
    std::vector<std::shared_ptr<const MCADStrip>> faceStrips;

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

/// After meshing: exact normals from the surfaces (once per triangulation), then the layout of
/// the output arrays (Mesh.cpp). Faces without triangles keep their number.
void MCADFinishMesh(MCADDocument &document);

/// The meshed shapes' bounding-box diagonal, worked out once; negative without geometry.
double MCADMeshDiagonal(MCADDocument &document, const TopoDS_Shape &all);
