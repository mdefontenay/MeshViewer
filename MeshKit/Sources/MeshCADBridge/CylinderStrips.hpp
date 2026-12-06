// Cylinder faces meshed from their borders' points instead of by OpenCASCADE (Lessons §3).

#pragma once

#include "CADDocument.hpp"

#include <TopoDS_TShape.hxx>

#include <unordered_set>

/// Finds the candidates, once: cylinder faces that are a full band (two whole circles, the rest
/// seams) or a single outline without seams, every border shared with a face that isn't a candidate.
void MCADFindCylinderStrips(MCADDocument &document);

/// The candidates' faces, for leaving them out of OpenCASCADE's meshing.
std::unordered_set<const TopoDS_TShape *> MCADCylinderStripFaces(const MCADDocument &document);

/// After OpenCASCADE meshed the other faces: each candidate's triangles from its borders' points
/// on the neighboring faces (so no gap), into `document.faceStrips`, when every triangle is within
/// the deflection. Returns the faces it couldn't do (an outline that doubles back along the
/// angle, a neighbor without triangles…), for OpenCASCADE to mesh.
std::vector<TopoDS_Face> MCADMeshCylinderStrips(MCADDocument &document, double deflection);
