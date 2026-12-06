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
/// - extras: also read colors with opacity, layers and hidden parts, materials, face names, part
///   numbers, header data and saved views (the MCADPartInfo… functions below). Previews pass false
///   and don't pay for them.
/// - parallelRepair: translate files made only of solids without OpenCASCADE's repairs, then
///   repair every solid at once with the same settings (the same shapes, several times faster).
///   False repairs as the translator does, one solid after the other (for tests).
MCADDocument *_Nullable MCADReadSTEP(const char *path, bool parallelRepair, bool extras, MCADCallbacks callbacks,
                                     MCADStatus *status);

/// How MCADReadSTEP went, for the log.
typedef struct MCADTranslation {
    double parseMilliseconds, translateMilliseconds, repairMilliseconds, collectMilliseconds;
    /// Whether the solids were repaired in parallel (else during translation, on one core).
    bool repairedInParallel;
} MCADTranslation;

MCADTranslation MCADGetTranslation(const MCADDocument *document);

/// Meshes every face (again, replacing the previous triangles), faces in parallel, with
/// OpenCASCADE's Delabella triangulator, and computes exact normals from the surfaces.
/// - linearDeflection: the largest distance between a triangle and the surface, as a fraction
///   of the model's bounding-box diagonal.
/// - angularDeflection: the largest angle between neighboring triangles' normals, in radians.
MCADStatus MCADMesh(MCADDocument *document, double linearDeflection, double angularDeflection,
                    MCADCallbacks callbacks);

/// How MCADMeshPreview went.
typedef struct MCADPreviewMesh {
    /// Faces left out for being smaller than asked (cylinder faces aside).
    size_t skippedFaces;
    /// Of the kept faces' summed sizes, the share meshed (largest first): 1 unless stopped.
    double meshedShare;
    /// Stopped by `isCancelled`: the batches done are kept (the model is still valid).
    bool stopped;
} MCADPreviewMesh;

/// Meshes for a preview (DESIGN.md §6): like MCADMesh, but faces whose bounding box is smaller
/// than `minFaceSize` × the model's diagonal are left without triangles, and the rest are meshed
/// largest first, in batches (each in parallel). `isCancelled` stops it between or inside
/// batches, keeping what's done: OK as long as some triangles exist.
MCADStatus MCADMeshPreview(MCADDocument *document, double linearDeflection, double angularDeflection,
                           double minFaceSize, MCADCallbacks callbacks, MCADPreviewMesh *result);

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

/// The exact mass properties of a part for a density of 1, from its surfaces, placed where the
/// file puts it, in millimeters: volume (mm³), center of mass (mm), and the inertia tensor about
/// the center of mass (volume × mm², 3 × 3, row by row, axes parallel to the file's). False for
/// loose faces. Can take a while: call it off the main thread, one call at a time per document.
typedef struct MCADMassProperties {
    double volume;
    double center[3];
    double inertia[9];
} MCADMassProperties;

bool MCADPartMassProperties(const MCADDocument *document, size_t part, MCADMassProperties *result);

// What the file holds beyond its shapes, when MCADReadSTEP was asked for extras (else all empty).

typedef struct MCADPartInfo {
    bool hasColor;
    /// sRGB 0–1 and opacity.
    float color[4];
    /// Hidden in the CAD program (its own style, or every layer it's on is off).
    bool hidden;
    /// Index of its material, or -1.
    int32_t material;
    /// Parts with the same product and solid, this one included.
    uint32_t repeats;
} MCADPartInfo;

bool MCADHasExtras(const MCADDocument *document);
MCADPartInfo MCADGetPartInfo(const MCADDocument *document, size_t part);
/// UTF-8, "" when the file has none; valid until MCADRelease.
const char *MCADPartLayer(const MCADDocument *document, size_t part);
const char *MCADPartNumber(const MCADDocument *document, size_t part);
const char *MCADPartDescription(const MCADDocument *document, size_t part);
/// The name of a face of a shape (its index within the shape), or "".
const char *MCADFaceName(const MCADDocument *document, size_t shape, size_t face);

size_t MCADMaterialCount(const MCADDocument *document);
const char *MCADMaterialName(const MCADDocument *document, size_t material);
const char *MCADMaterialDescription(const MCADDocument *document, size_t material);
/// kg/m³.
double MCADMaterialDensity(const MCADDocument *document, size_t material);

/// Header data as keys ("name", "author", "company", "date", "software", "revision", "units") and values.
size_t MCADMetadataCount(const MCADDocument *document);
const char *MCADMetadataKey(const MCADDocument *document, size_t index);
const char *MCADMetadataValue(const MCADDocument *document, size_t index);

size_t MCADViewCount(const MCADDocument *document);
const char *MCADViewName(const MCADDocument *document, size_t view);
/// The direction looked along, then the up direction.
void MCADViewDirections(const MCADDocument *document, size_t view, double result[_Nonnull 6]);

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

/// How well the last MCADMesh follows the surfaces, and whether neighboring faces meet (for tests).
/// Deviation: at every triangle's center and edge midpoints, the distance between the flat triangle
/// and the surface at the same (u, v). Gaps: on every border between two faces, the distance
/// between the two faces' nodes there (0: they share the points, no crack).
/// Whether simple cylinder faces are meshed from their borders' points (the default) or by
/// OpenCASCADE; for tests (Lessons §3).
void MCADSetCylinderStrips(MCADDocument *document, bool strips);

typedef struct MCADMeshCheck {
    double deflection;          ///< what was asked for (model units)
    double maxDeviation;        ///< over every face
    double maxDeviationRatio;   ///< the worst face's deviation / deflection
    double meanDeviation;
    double deviation999;        ///< 99.9 % of the points are closer than this
    double shareOverDeflection; ///< of the points, farther than the deflection
    size_t facesWithoutUV;      ///< not measured
    size_t bordersCompared;
    size_t bordersMismatched;   ///< different node counts on the two sides, or no polygon on one
    double maxBorderGap;
    size_t cylinderStrips;      ///< cylinder faces meshed from their borders' points
    size_t cylinderStripTriangles;
    double maxStripGap;         ///< strips' border points against their neighbors' (0: the same)
    /// The cylinder faces OpenCASCADE meshed (strips off): its normals against the exact radial ones (degrees).
    double maxCylinderNormalError;
} MCADMeshCheck;

MCADMeshCheck MCADCheckMesh(const MCADDocument *document);

/// One part to write back to STEP.
typedef struct MCADExportPart {
    size_t part;
    /// UTF-8; valid during the call.
    const char *name;
    /// sRGB, 0–1.
    float color[3];
    /// The Edit tool's motion in file coordinates, after the part's placement: a rigid 3 × 4
    /// matrix, row by row (it may mirror).
    double edit[12];
} MCADExportPart;

/// Writes the parts' exact shapes to a STEP file (millimeters), each moved by its edit, with its
/// name and color. One at a time with reading (OpenCASCADE's settings are global).
MCADStatus MCADWriteSTEP(const MCADDocument *document, const char *path, const MCADExportPart *parts,
                         size_t count, MCADCallbacks callbacks);

void MCADRelease(MCADDocument *_Nullable document);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif
