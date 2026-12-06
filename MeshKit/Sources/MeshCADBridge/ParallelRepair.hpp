// Private to MeshCADBridge: repairing a STEP file's solids in parallel (ParallelRepair.cpp).

#pragma once

#include "CADDocument.hpp"

#include <StepData_StepModel.hxx>
#include <Transfer_TransientProcess.hxx>
#include <XSAlgo_ShapeProcessor.hxx>

#include <unordered_map>

/// Translate without repairs (`prepare` says when that's allowed), then `repair` every solid at
/// once with the translator's own settings; `repaired` swaps them into a translated shape.
struct MCADParallelRepair {
    /// Whether the file is made only of solids (each with one repair tolerance). Call after parsing.
    bool prepare(const occ::handle<StepData_StepModel> &model);

    /// Repairs every solid of the translated document. False when they can't be repaired
    /// separately (they share geometry, or a repair didn't give one solid): read the file again
    /// with the translator's repairs. Reports progress from base to base + span.
    bool repair(const occ::handle<Transfer_TransientProcess> &process, const XSAlgo_ShapeProcessor::ParameterMap &settings,
                MCADCallbacks callbacks, double progressBase, double progressSpan);

    /// The shape with its solids repaired (the same shape if there was nothing to repair).
    TopoDS_Shape repaired(const TopoDS_Shape &shape);

private:
    /// A solid of the file and the tolerance of the representation it's in.
    struct Solid {
        occ::handle<Standard_Transient> entity;
        double precision;
    };
    std::vector<Solid> solids;
    double maxPrecision = 1;
    std::unordered_map<const void *, TopoDS_Shape> replacements; ///< by the translated solid's TShape
    std::unordered_map<const void *, TopoDS_Shape> compounds;    ///< rebuilt products, by TShape
};
