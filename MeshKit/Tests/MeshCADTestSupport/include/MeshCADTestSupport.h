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

/// Writes parts with extras: "Steel Box" (10 × 20 × 30, red, material Steel 7.85 g/cm³, layer
/// "Frame", its first written face named "inlet"), "Glass Ball" (sphere of radius 5, blue at 40 % opacity,
/// material Glass 2.5), "Secret Box" (5 × 5 × 5 on the layer "Hidden", which is off), and an
/// assembly "Rig" with three copies of the cylinder "Bolt" (radius 1, height 4, no material).
bool MCADTestWriteStyled(const char *_Nonnull path);

/// Writes parts to weigh: "Steel Box" (10 × 20 × 30 from the origin, 7.85 g/cm³), "Aluminium
/// Sphere" (radius 10 at (100, 0, 0), 2.7), "Left Cube" and "Right Cube" (10³ at (200, 0, 0) and
/// (230, 0, 0), 1 g/cm³ each), "Bare Cube" (10³, no material).
bool MCADTestWriteMassParts(const char *_Nonnull path);

#ifdef __cplusplus
}
#endif

#endif
