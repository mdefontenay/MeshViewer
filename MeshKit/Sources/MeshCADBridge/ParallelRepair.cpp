// Repairing a STEP file's solids in parallel, after translation (DESIGN.md §5.3, Lessons §3).
//
// OpenCASCADE repairs (ShapeFix) each solid as it translates it, on one core: 92–98 % of the
// translation time. The repair of one solid doesn't depend on the others, so when the file allows
// it the reader translates without repairs and this file runs the same repair, with the same
// settings, on every solid at once. The result is the same shapes.

#include "ParallelRepair.hpp"

#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <OSD_Parallel.hxx>
#include <STEPConstruct_UnitContext.hxx>
#include <ShapeProcess_OperLibrary.hxx>
#include <StepData_Factors.hxx>
#include <StepData_StepModel.hxx>
#include <StepGeom_Axis2Placement3d.hxx>
#include <StepGeom_GeomRepContextAndGlobUnitAssCtxAndGlobUncertaintyAssCtx.hxx>
#include <StepGeom_GeometricRepresentationContextAndGlobalUnitAssignedContext.hxx>
#include <StepRepr_GlobalUncertaintyAssignedContext.hxx>
#include <StepRepr_GlobalUnitAssignedContext.hxx>
#include <StepRepr_MappedItem.hxx>
#include <StepRepr_RepresentationContext.hxx>
#include <StepShape_ManifoldSolidBrep.hxx>
#include <StepShape_ShapeRepresentation.hxx>
#include <TopExp.hxx>
#include <TransferBRep.hxx>
#include <Transfer_TransientProcess.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Compound.hxx>
#include <TopoDS_Iterator.hxx>

#include <algorithm>
#include <atomic>
#include <unordered_map>
#include <unordered_set>

namespace {

/// The tolerance OpenCASCADE's STEP translator repairs a representation's shapes with
/// (STEPControl_ActorRead::PrepareUnits): the file's uncertainty in millimeters, or the default.
double repairPrecision(const occ::handle<StepRepr_Representation> &representation, const DESTEP_Parameters &parameters) {
    if (parameters.ReadPrecisionMode == DESTEP_Parameters::ReadMode_Precision_User) {
        return parameters.ReadPrecisionVal;
    }
    occ::handle<StepRepr_RepresentationContext> context = representation->ContextOfItems();
    if (context.IsNull()) {
        return parameters.ReadPrecisionVal;
    }
    STEPConstruct_UnitContext unit;
    occ::handle<StepRepr_GlobalUnitAssignedContext> units;
    occ::handle<StepRepr_GlobalUncertaintyAssignedContext> uncertainty;
    if (auto c = occ::down_cast<StepGeom_GeometricRepresentationContextAndGlobalUnitAssignedContext>(context)) {
        units = c->GlobalUnitAssignedContext();
    }
    if (auto c = occ::down_cast<StepGeom_GeomRepContextAndGlobUnitAssCtxAndGlobUncertaintyAssCtx>(context)) {
        units = c->GlobalUnitAssignedContext();
        uncertainty = c->GlobalUncertaintyAssignedContext();
    }
    StepData_Factors factors;
    if (!units.IsNull()) unit.ComputeFactors(units, factors);
    if (!uncertainty.IsNull()) unit.ComputeTolerance(uncertainty);
    return unit.HasUncertainty() ? unit.Uncertainty() * unit.LengthFactor() : parameters.ReadPrecisionVal;
}

/// Pointers to everything a repair may change in a solid: its edges, vertices, curves and surfaces.
void collectParts(const TopoDS_Shape &solid, std::vector<const void *> &out) {
    NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher> map;
    TopExp::MapShapes(solid, TopAbs_EDGE, map);
    TopExp::MapShapes(solid, TopAbs_VERTEX, map);
    TopExp::MapShapes(solid, TopAbs_FACE, map);
    for (int i = 1; i <= map.Extent(); i++) {
        const TopoDS_Shape &s = map(i);
        out.push_back(s.TShape().get());
        if (s.ShapeType() == TopAbs_FACE) {
            TopLoc_Location location;
            out.push_back(BRep_Tool::Surface(TopoDS::Face(s), location).get());
        } else if (s.ShapeType() == TopAbs_EDGE) {
            double first, last;
            TopLoc_Location location;
            out.push_back(BRep_Tool::Curve(TopoDS::Edge(s), location, first, last).get());
        }
    }
}

} // namespace

bool MCADParallelRepair::prepare(const occ::handle<StepData_StepModel> &model) {
    // Only files made of solids: each one is repaired on its own, with the tolerance of the
    // representation it's in. Surface models, wireframes, tessellations and non-manifold shapes
    // are repaired by the translator as before.
    maxPrecision = model->InternalParameters.ReadMaxPrecisionVal;
    std::unordered_map<const Standard_Transient *, size_t> seen;
    for (int i = 1; i <= model->NbEntities(); i++) {
        auto representation = occ::down_cast<StepShape_ShapeRepresentation>(model->Value(i));
        if (representation.IsNull()) continue;
        double precision = -1;
        for (int k = 1; k <= representation->NbItems(); k++) {
            const occ::handle<StepRepr_RepresentationItem> &item = representation->ItemsValue(k);
            if (item->IsKind(STANDARD_TYPE(StepShape_ManifoldSolidBrep))) {
                if (precision < 0) precision = repairPrecision(representation, model->InternalParameters);
                auto [found, added] = seen.emplace(item.get(), solids.size());
                if (added) {
                    solids.push_back({item, precision});
                } else if (solids[found->second].precision != precision) {
                    return false; // one solid in two representations with different tolerances
                }
            } else if (!item->IsKind(STANDARD_TYPE(StepGeom_Axis2Placement3d)) &&
                       !item->IsKind(STANDARD_TYPE(StepRepr_MappedItem))) {
                return false;
            }
        }
    }
    return !solids.empty();
}

bool MCADParallelRepair::repair(const occ::handle<Transfer_TransientProcess> &process,
                                const XSAlgo_ShapeProcessor::ParameterMap &settings, MCADCallbacks callbacks,
                                double progressBase, double progressSpan) {
    // Every translated solid once (no placement, forward), with its tolerance.
    std::vector<TopoDS_Shape> shapes;
    std::vector<double> precisions;
    std::unordered_set<const void *> seen;
    for (const Solid &solid : solids) {
        TopoDS_Shape shape = TransferBRep::ShapeResult(process, solid.entity);
        if (shape.IsNull()) continue; // not used by the file's products
        if (shape.ShapeType() != TopAbs_SOLID) return false;
        shape = shape.Located(TopLoc_Location()).Oriented(TopAbs_FORWARD);
        if (seen.insert(shape.TShape().get()).second) {
            shapes.push_back(shape);
            precisions.push_back(solid.precision);
        }
    }
    // Solids sharing an edge, a surface… would be repaired at the same time: the translator does
    // those one after the other.
    std::unordered_map<const void *, size_t> owners;
    std::vector<size_t> sizes(shapes.size());
    for (size_t s = 0; s < shapes.size(); s++) {
        std::vector<const void *> parts;
        collectParts(shapes[s], parts);
        sizes[s] = parts.size();
        for (const void *part : parts) {
            if (part == nullptr) continue;
            auto [found, added] = owners.emplace(part, s);
            if (!added && found->second != s) return false;
        }
    }

    // Largest first, so a big solid doesn't start last and keep one core busy alone.
    std::vector<size_t> order(shapes.size());
    for (size_t i = 0; i < order.size(); i++) order[i] = i;
    std::sort(order.begin(), order.end(), [&](size_t a, size_t b) { return sizes[a] > sizes[b]; });

    ShapeProcess::OperationsFlags operations;
    operations.set(ShapeProcess::Operation::FixShape); // STEPControl_Reader's default
    ShapeProcess_OperLibrary::Init(); // registers the operations once, before the threads read them

    std::vector<TopoDS_Shape> repaired(shapes.size());
    std::atomic<bool> failed = false;
    std::atomic<size_t> done = 0;
    OSD_Parallel::For(0, int(order.size()), [&](int i) {
        if (failed || MCADIsCancelled(callbacks)) return;
        size_t s = order[size_t(i)];
        try {
            // As STEPControl_ActorRead does for each solid it translates.
            XSAlgo_ShapeProcessor::ParameterMap parameters = settings;
            XSAlgo_ShapeProcessor::SetParameter("FixShape.Tolerance3d", precisions[s], true, parameters);
            XSAlgo_ShapeProcessor::SetParameter("FixShape.MaxTolerance3d", std::max(precisions[s], maxPrecision), true, parameters);
            XSAlgo_ShapeProcessor processor(parameters);
            repaired[s] = processor.ProcessShape(shapes[s], operations, Message_ProgressRange());
            if (repaired[s].IsNull() || repaired[s].ShapeType() != TopAbs_SOLID) failed = true;
        } catch (...) {
            failed = true;
        }
        MCADReport(callbacks, progressBase + progressSpan * double(++done) / double(shapes.size()));
    });
    if (failed) return false;
    for (size_t s = 0; s < shapes.size(); s++) {
        replacements[shapes[s].TShape().get()] = repaired[s];
    }
    return true;
}

TopoDS_Shape MCADParallelRepair::repaired(const TopoDS_Shape &shape) {
    if (replacements.empty()) return shape;
    TopoDS_Shape result;
    if (shape.ShapeType() == TopAbs_SOLID) {
        auto found = replacements.find(shape.TShape().get());
        if (found == replacements.end()) return shape;
        result = found->second;
    } else if (shape.ShapeType() == TopAbs_COMPOUND) {
        const void *key = shape.TShape().get();
        auto found = compounds.find(key);
        if (found != compounds.end()) {
            result = found->second;
        } else {
            // The same compound, without placement, holding the repaired shapes (a product used
            // several times is rebuilt once, so its copies still share their geometry).
            TopoDS_Compound compound;
            BRep_Builder builder;
            builder.MakeCompound(compound);
            for (TopoDS_Iterator it(shape.Located(TopLoc_Location()).Oriented(TopAbs_FORWARD), false, false); it.More(); it.Next()) {
                builder.Add(compound, repaired(it.Value()));
            }
            compounds[key] = compound;
            result = compound;
        }
    } else {
        return shape;
    }
    result.Location(shape.Location() * result.Location());
    result.Orientation(TopAbs::Compose(result.Orientation(), shape.Orientation()));
    return result;
}
