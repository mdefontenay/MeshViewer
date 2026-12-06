// Meshing for previews (DESIGN.md §6): small faces left out, the rest in batches, largest
// first, so a preview that runs out of time or memory still has the faces that show.

#include "CylinderStrips.hpp"

#include <BRepBndLib.hxx>
#include <BRepMesh_Context.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRep_Builder.hxx>
#include <Bnd_Box.hxx>
#include <IMeshTools_Parameters.hxx>
#include <OSD_Parallel.hxx>
#include <Standard_Failure.hxx>
#include <TopoDS_Compound.hxx>

#include <algorithm>
#include <cmath>
#include <numeric>

extern "C" MCADStatus MCADMeshPreview(MCADDocument *document, double linearDeflection, double angularDeflection,
                                      double minFaceSize, MCADCallbacks callbacks, MCADPreviewMesh *result) {
    *result = MCADPreviewMesh{};
    try {
        BRep_Builder builder;
        TopoDS_Compound all;
        builder.MakeCompound(all);
        for (const TopoDS_Shape &root : document->meshRoots) builder.Add(all, root);
        double diagonal = MCADMeshDiagonal(*document, all);
        if (diagonal < 0) return MCADStatusNoGeometry;
        if (!document->cylinderFacesFound) MCADFindCylinderStrips(*document);
        bool strips = document->cylinderStrips && !document->cylinderFaces.empty();
        std::unordered_set<const TopoDS_TShape *> cylinders;
        if (strips) cylinders = MCADCylinderStripFaces(*document);
        document->faceStrips.clear();

        // Every shape's faces once (shared by its copies), with their size: the box's diagonal.
        std::vector<const TopoDS_Face *> faces;
        for (const MCADShape &shape : document->shapes) {
            for (const TopoDS_Face &face : shape.faces) {
                if (!cylinders.count(face.TShape().get())) faces.push_back(&face);
            }
        }
        std::vector<double> sizes(faces.size());
        OSD_Parallel::For(0, int(faces.size()), [&](int i) {
            Bnd_Box box;
            BRepBndLib::Add(*faces[size_t(i)], box, false);
            sizes[size_t(i)] = box.IsVoid() ? 0 : std::sqrt(box.SquareExtent());
        });
        std::vector<size_t> order(faces.size());
        std::iota(order.begin(), order.end(), 0);
        std::sort(order.begin(), order.end(), [&](size_t a, size_t b) { return sizes[a] > sizes[b]; });
        double smallest = minFaceSize * diagonal, total = 0, meshed = 0;
        size_t kept = 0;
        for (size_t i : order) {
            if (sizes[i] < smallest) break;
            total += sizes[i];
            kept++;
        }
        result->skippedFaces = faces.size() - kept;

        IMeshTools_Parameters parameters;
        parameters.Deflection = linearDeflection * diagonal;
        document->meshDeflection = parameters.Deflection;
        parameters.Angle = angularDeflection;
        parameters.InParallel = true;
        parameters.AllowQualityDecrease = true;

        // Batches of faces, each meshed in parallel and then let go (OpenCASCADE's per-face data
        // lives until the end of a Perform): a fraction of the peak, and a place to stop.
        size_t batch = std::max<size_t>(64, kept / 8);
        for (size_t first = 0; first < kept; first += batch) {
            if (MCADIsCancelled(callbacks)) {
                result->stopped = true;
                break;
            }
            TopoDS_Compound part;
            builder.MakeCompound(part);
            size_t end = std::min(kept, first + batch);
            for (size_t k = first; k < end; k++) builder.Add(part, *faces[order[k]]);
            BRepMesh_IncrementalMesh mesher;
            mesher.SetShape(part);
            mesher.ChangeParameters() = parameters;
            occ::handle<MCADProgress> progress = new MCADProgress(callbacks, double(first) / double(kept), double(end - first) / double(kept));
            mesher.Perform(new BRepMesh_Context(IMeshTools_MeshAlgoType_Delabella), progress->Start());
            if (MCADIsCancelled(callbacks)) {
                result->stopped = true; // this batch's finished faces stay
                break;
            }
            for (size_t k = first; k < end; k++) meshed += sizes[order[k]];
        }
        result->meshedShare = total > 0 ? meshed / total : 0;
        if (strips) {
            // Cylinders from their neighbors' points; those that can't go to OpenCASCADE if there's time.
            std::vector<TopoDS_Face> failed = MCADMeshCylinderStrips(*document, parameters.Deflection);
            if (!failed.empty() && !result->stopped) {
                TopoDS_Compound rest;
                builder.MakeCompound(rest);
                for (const TopoDS_Face &face : failed) builder.Add(rest, face);
                BRepMesh_IncrementalMesh again;
                again.SetShape(rest);
                again.ChangeParameters() = parameters;
                occ::handle<MCADProgress> progress = new MCADProgress(callbacks, 1, 0);
                again.Perform(new BRepMesh_Context(IMeshTools_MeshAlgoType_Delabella), progress->Start());
            }
        }
        MCADFinishMesh(*document);
        return document->triangleCount == 0 ? MCADStatusMeshingFailed : MCADStatusOK;
    } catch (const Standard_Failure &) {
        return MCADStatusMeshingFailed;
    } catch (...) {
        return MCADStatusMeshingFailed;
    }
}
