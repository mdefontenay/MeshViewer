// STEP files for the MeshCAD tests, written by OpenCASCADE itself.

#ifndef MESH_CAD_TEST_SUPPORT_H
#define MESH_CAD_TEST_SUPPORT_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Writes a STEP file with two named boxes, in millimeters:
/// "Boîte A" from (0, 0, 0) to (10, 20, 30) and "Box B" from (20, 0, 0) to (25, 5, 5).
bool MCADTestWriteTwoBoxes(const char *_Nonnull path);

/// Writes a cylinder "Cylinder": radius 5, height 10, its axis along Z from the origin.
bool MCADTestWriteCylinder(const char *_Nonnull path);

/// Writes an assembly with two copies of one box product "Block" (10 × 10 × 10), at the
/// origin and moved by 100 along X.
bool MCADTestWriteTwoCopies(const char *_Nonnull path);

#ifdef __cplusplus
}
#endif

#endif
