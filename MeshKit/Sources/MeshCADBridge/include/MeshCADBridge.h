// The small C API over OpenCASCADE (DESIGN.md §7). Swift sees only this header; the C++ stays
// inside this target, so C++ interoperability mode stays out of the rest of MeshKit.
//
// Use: MCADReadSTEP once, then MCADMesh (again for another level), MCADGetCounts and
// MCADCopyMesh after each, then MCADRelease. Every function catches OpenCASCADE's exceptions
// and returns a status instead.
//
// Structure (DESIGN.md §5.3): a *shape* is geometry stored once; a *part* is one placed copy of
// a shape (a solid, or the loose faces of a product). Faces are numbered across all shapes,
// shape by shape; each face's triangles are consecutive. Parts, shapes and faces keep their
// numbers when the file is meshed again.

#ifndef MESH_CAD_BRIDGE_H
#define MESH_CAD_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma clang assume_nonnull begin

typedef enum __attribute__((enum_extensibility(closed))) MCADStatus {
    MCADStatusOK,
    /// The file isn't a STEP file, or OpenCASCADE couldn't translate it.
    MCADStatusInvalidFile,
    /// The file was read but has no faces.
    MCADStatusNoGeometry,
    MCADStatusMeshingFailed,
    MCADStatusCancelled,
} MCADStatus;

/// Progress and cancellation, called from OpenCASCADE's threads.
typedef struct MCADCallbacks {
    void *_Nullable context;
    /// Fraction done in the current call, 0…1, rising.
    void (*_Nullable progress)(void *_Nullable context, double fraction);
    bool (*_Nullable isCancelled)(void *_Nullable context);
} MCADCallbacks;

typedef struct MCADDocument MCADDocument;

/// Reads a STEP file. Returns NULL and sets `status` if it fails.
MCADDocument *_Nullable MCADReadSTEP(const char *path, MCADCallbacks callbacks, MCADStatus *status);

/// Meshes every face (again, replacing the previous triangles), faces in parallel, with
/// OpenCASCADE's Delabella triangulator, and computes exact normals from the surfaces.
/// - linearDeflection: the largest distance between a triangle and the surface, as a fraction
///   of the model's bounding-box diagonal.
/// - angularDeflection: the largest angle between neighboring triangles' normals, in radians.
MCADStatus MCADMesh(MCADDocument *document, double linearDeflection, double angularDeflection,
                    MCADCallbacks callbacks);

/// Nodes, triangles and border segments are 0 until the first MCADMesh.
typedef struct MCADCounts {
    size_t parts, shapes, faces, nodes, triangles, borderSegments, assemblies;
} MCADCounts;

MCADCounts MCADGetCounts(const MCADDocument *document);

/// The part's name in UTF-8, or "" if the file doesn't name it. Valid until MCADRelease.
/// The unit the file was made in, as OpenCASCADE names it ("mm", "INCH"); empty if none.
/// Coordinates are in millimeters whatever it is.
const char *MCADLengthUnit(const MCADDocument *document);

const char *MCADPartName(const MCADDocument *document, size_t part);
/// The shape the part is a copy of.
uint32_t MCADPartShape(const MCADDocument *document, size_t part);
/// Where the part is: shape coordinates → file coordinates, a 3 × 4 matrix, row by row.
void MCADPartPlacement(const MCADDocument *document, size_t part, double matrix[_Nonnull 12]);

/// The file's assemblies, parents before their children. `MCADNoAssembly` means "at the top".
#define MCADNoAssembly UINT32_MAX
/// The assembly the part is in.
uint32_t MCADPartAssembly(const MCADDocument *document, size_t part);
/// The assembly's name in UTF-8, or "". Valid until MCADRelease.
const char *MCADAssemblyName(const MCADDocument *document, size_t assembly);
uint32_t MCADAssemblyParent(const MCADDocument *document, size_t assembly);

/// The exact volume of a solid shape, from its surfaces (closed shells only), in shape
/// coordinates. False for loose faces or if it has none. Can take a while: call it off the
/// main thread, one call at a time per document.
bool MCADShapeVolume(const MCADDocument *document, size_t shape, double *volume);

/// The exact area of one of a shape's faces (its index within the shape), in shape coordinates,
/// from its surface. A few milliseconds; one call at a time per document.
bool MCADShapeFaceArea(const MCADDocument *document, size_t shape, size_t face, double *area);

/// Where MCADCopyMesh writes, sized from MCADGetCounts. "First" arrays have one more entry than
/// their count: item i spans first[i] ..< first[i + 1].
typedef struct MCADMeshArrays {
    double *positions;          ///< 3 per node, shape coordinates
    float *normals;             ///< 3 per node, unit, pointing out of the face
    uint32_t *corners;          ///< 3 node indices per triangle, counterclockwise seen from outside
    uint32_t *triangleFaces;    ///< per triangle: its face
    uint32_t *faceFirstTriangle;   ///< faces + 1
    uint32_t *shapeFirstFace;      ///< shapes + 1
    uint32_t *shapeFirstNode;      ///< shapes + 1
    uint32_t *shapeFirstTriangle;  ///< shapes + 1
    uint32_t *shapeFirstBorder;    ///< shapes + 1
    uint32_t *borderNodes;      ///< 2 nodes per border segment
    uint32_t *borderFaces;      ///< 2 faces per border segment; UINT32_MAX when it borders one face
} MCADMeshArrays;

/// Copies the last mesh, in parallel.
void MCADCopyMesh(const MCADDocument *document, MCADMeshArrays arrays);

void MCADRelease(MCADDocument *_Nullable document);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif
