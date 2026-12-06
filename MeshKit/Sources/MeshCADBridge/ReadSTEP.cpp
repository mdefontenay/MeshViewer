// Reading a STEP file into parts, shapes, faces and borders (DESIGN.md §5.3).

#include "ParallelRepair.hpp"
#include "ReadExtras.hpp"

#include <BRepGProp.hxx>
#include <gp_Mat.hxx>
#include <BRep_Tool.hxx>
#include <GProp_GProps.hxx>
#include <Message.hxx>
#include <Message_Messenger.hxx>
#include <Message_PrinterOStream.hxx>
#include <NCollection_IndexedDataMap.hxx>
#include <NCollection_IndexedMap.hxx>
#include <NCollection_Map.hxx>
#include <STEPCAFControl_Reader.hxx>
#include <Standard_Failure.hxx>
#include <TCollection_AsciiString.hxx>
#include <TDataStd_Name.hxx>
#include <TDocStd_Document.hxx>
#include <TopExp_Explorer.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <TopoDS.hxx>
#include <StepData_StepModel.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <XSControl_TransferReader.hxx>
#include <XSControl_WorkSession.hxx>

#include <chrono>
#include <cmath>
#include <map>
#include <memory>
#include <mutex>
#include <tuple>

std::mutex &MCADTranslationMutex() {
    static std::mutex mutex;
    return mutex;
}

void MCADSilenceMessages() {
    static std::once_flag once;
    std::call_once(once, [] {
        Message::DefaultMessenger()->RemovePrinters(STANDARD_TYPE(Message_PrinterOStream));
    });
}

namespace {

std::string nameOf(const TDF_Label &label) {
    occ::handle<TDataStd_Name> name;
    if (label.IsNull() || !label.FindAttribute(TDataStd_Name::GetID(), name)) {
        return {};
    }
    return TCollection_AsciiString(name->Get()).ToCString(); // 0 replacement: UTF-8
}

/// A shape's faces (each once) and the borders between them, from the topology.
MCADShape makeShape(const TopoDS_Shape &base, bool looseFacesOnly) {
    MCADShape shape;
    shape.base = base;
    shape.isSolid = !looseFacesOnly;
    NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher> faces;
    for (TopExp_Explorer it(base, TopAbs_FACE, looseFacesOnly ? TopAbs_SOLID : TopAbs_SHAPE); it.More(); it.Next()) {
        faces.Add(it.Current());
    }
    // Each edge with the faces it's found in (a seam is found twice in the same face).
    NCollection_IndexedDataMap<TopoDS_Shape, std::vector<uint32_t>, TopTools_ShapeMapHasher> edges;
    for (int f = 1; f <= faces.Extent(); f++) {
        const TopoDS_Face &face = TopoDS::Face(faces(f));
        shape.faces.push_back(face);
        for (TopExp_Explorer it(face, TopAbs_EDGE); it.More(); it.Next()) {
            const TopoDS_Edge &edge = TopoDS::Edge(it.Current());
            if (BRep_Tool::Degenerated(edge)) {
                continue;
            }
            if (std::vector<uint32_t> *found = edges.ChangeSeek(edge)) {
                found->push_back(uint32_t(f - 1));
            } else {
                edges.Add(edge, {uint32_t(f - 1)});
            }
        }
    }
    for (int e = 1; e <= edges.Extent(); e++) {
        std::vector<uint32_t> adjacent;
        for (uint32_t f : edges(e)) {
            if (std::find(adjacent.begin(), adjacent.end(), f) == adjacent.end()) adjacent.push_back(f);
        }
        const TopoDS_Edge &edge = TopoDS::Edge(edges.FindKey(e)); // as found in the first face
        if (adjacent.size() == 1 && BRep_Tool::IsClosed(edge, shape.faces[adjacent[0]])) {
            continue; // a seam: the same face on both sides, not a border
        }
        shape.borders.push_back({edge, adjacent[0], adjacent.size() > 1 ? adjacent[1] : MCADNoFace});
    }
    return shape;
}

/// Collects parts from the XCAF document: assemblies are walked down to their products (each
/// assembly is kept, with its parent, for the parts list), each product's solids become parts,
/// and its faces outside solids one more part. Copies of the same geometry share one shape.
class PartCollector {
public:
    PartCollector(const occ::handle<XCAFDoc_ShapeTool> &shapeTool, MCADParallelRepair &repair, MCADDocument &document,
                  MCADExtrasReader *extras)
        : shapeTool(shapeTool), repair(repair), document(document), extras(extras) {}

    /// `component`: the instance of the product in its assembly (null at the top).
    void visit(const TDF_Label &label, const TopLoc_Location &location, const std::string &name, uint32_t assembly,
               const TDF_Label &component = TDF_Label()) {
        if (XCAFDoc_ShapeTool::IsAssembly(label)) {
            uint32_t self = uint32_t(document.assemblies.size());
            document.assemblies.push_back({name, assembly});
            NCollection_Sequence<TDF_Label> components;
            XCAFDoc_ShapeTool::GetComponents(label, components, false);
            for (const TDF_Label &component : components) {
                TDF_Label product;
                if (!XCAFDoc_ShapeTool::GetReferredShape(component, product)) {
                    continue;
                }
                std::string productName = nameOf(product);
                visit(product, location * XCAFDoc_ShapeTool::GetLocation(component),
                      productName.empty() ? nameOf(component) : productName, self, component);
            }
            return;
        }
        addProduct(label, location, name, assembly, component);
    }

private:
    MCADExtrasReader *extras;
    occ::handle<XCAFDoc_ShapeTool> shapeTool;
    MCADParallelRepair &repair;
    MCADDocument &document;
    NCollection_Map<TopoDS_Shape, TopTools_ShapeMapHasher> seenRoots;
    /// (geometry, orientation, loose faces only) → shape number.
    std::map<std::tuple<const void *, int, bool>, uint32_t> shapeNumbers;

    void addProduct(const TDF_Label &label, const TopLoc_Location &location, const std::string &name, uint32_t assembly,
                    const TDF_Label &component) {
        TopoDS_Shape translated = XCAFDoc_ShapeTool::GetShape(label);
        if (translated.IsNull()) {
            return;
        }
        TopoDS_Shape shape = repair.repaired(translated);
        TopoDS_Shape root = shape.Located(TopLoc_Location());
        if (seenRoots.Add(root)) {
            document.meshRoots.push_back(root);
        }
        TopoDS_Shape placed = shape.Moved(location);

        // The labels hold the translated solids (their names), in the same order as the repaired ones.
        std::vector<TopoDS_Shape> solids;
        for (TopExp_Explorer it(translated, TopAbs_SOLID); it.More(); it.Next()) {
            solids.push_back(it.Current());
        }
        size_t i = 0;
        for (TopExp_Explorer it(placed, TopAbs_SOLID); it.More(); it.Next(), i++) {
            TDF_Label subLabel;
            std::string solidName;
            if (shapeTool->FindSubShape(label, solids[i], subLabel)) {
                solidName = nameOf(subLabel);
            }
            if (solidName.empty() && !name.empty()) {
                solidName = solids.size() > 1 ? name + " " + std::to_string(i + 1) : name;
            }
            addPart(solidName, it.Current(), false, assembly, extras, component, label, subLabel, translated, solids[i], uint32_t(i));
        }
        // Faces that aren't in a solid (surface models, loose shells).
        addPart(name, placed, true, assembly, extras, component, label, TDF_Label(), translated, translated, 0);
    }

    /// A placed solid or product: its geometry without the placement is the shape.
    void addPart(const std::string &name, const TopoDS_Shape &placed, bool looseFacesOnly, uint32_t assembly,
                 MCADExtrasReader *extras, const TDF_Label &component, const TDF_Label &product, const TDF_Label &solid,
                 const TopoDS_Shape &translatedProduct, const TopoDS_Shape &translatedSolid, uint32_t solidIndex) {
        TopoDS_Shape base = placed.Located(TopLoc_Location());
        auto key = std::make_tuple(static_cast<const void *>(base.TShape().get()), int(base.Orientation()), looseFacesOnly);
        auto found = shapeNumbers.find(key);
        uint32_t number;
        if (found != shapeNumbers.end()) {
            number = found->second;
        } else {
            MCADShape shape = makeShape(base, looseFacesOnly);
            if (shape.faces.empty()) {
                return;
            }
            number = uint32_t(document.shapes.size());
            if (extras) {
                // Face names go by position: only when the repaired solid kept the translated one's faces.
                std::vector<std::string> names = extras->faceNames(product, translatedSolid, looseFacesOnly);
                if (names.size() == shape.faces.size()) shape.faceNames = std::move(names);
            }
            document.shapes.push_back(std::move(shape));
            shapeNumbers[key] = number;
        }
        document.parts.push_back({name, number, placed.Location().Transformation(), assembly, {}});
        if (extras) {
            document.parts.back().extras = extras->partExtras(component, product, solid, looseFacesOnly, solidIndex);
        }
    }
};

/// Milliseconds since `start`, and restarts it.
double lap(std::chrono::steady_clock::time_point &start) {
    auto now = std::chrono::steady_clock::now();
    double milliseconds = std::chrono::duration<double, std::milli>(now - start).count();
    start = now;
    return milliseconds;
}

/// One translation: parsing, translating and collecting parts. With `parallelRepair`, files
/// that allow it are translated without repairs and their solids repaired in parallel
/// (ParallelRepair.cpp). Returns NULL with MCADStatusOK when the solids turned out not to be
/// repairable separately: translate again without `parallelRepair`.
MCADDocument *translate(const char *path, MCADCallbacks callbacks, bool parallelRepair, bool extras, MCADStatus *status) {
    auto start = std::chrono::steady_clock::now();
    MCADTranslation times = {};
    STEPCAFControl_Reader reader;
    reader.SetNameMode(true);
    // Colors, layers, materials, part numbers and saved views only when asked: previews skip them.
    reader.SetColorMode(extras);
    reader.SetLayerMode(extras);
    reader.SetPropsMode(false);
    reader.SetGDTMode(false);
    reader.SetMatMode(extras);
    reader.SetViewMode(extras);
    reader.SetMetaMode(false);
    reader.SetProductMetaMode(extras);
    reader.SetSHUOMode(false);

    // Parsing has no progress of its own: it's the first half, translation the second.
    if (reader.ReadFile(path) != IFSelect_RetDone) {
        *status = MCADStatusInvalidFile;
        return nullptr;
    }
    times.parseMilliseconds = lap(start);
    MCADReport(callbacks, 0.5);
    if (extras) {
        reader.ChangeReader().StepModel()->InternalParameters.ReadSubshapeNames = true; // face names
    }
    // The unit the file was made in (its first shape representation's).
    NCollection_Sequence<TCollection_AsciiString> lengthUnits, angleUnits, solidAngleUnits;
    reader.ChangeReader().FileUnits(lengthUnits, angleUnits, solidAngleUnits);
    std::string lengthUnit = lengthUnits.IsEmpty() ? std::string() : lengthUnits.First().ToCString();

    MCADParallelRepair repair;
    bool repairLater = parallelRepair && repair.prepare(reader.ChangeReader().StepModel());
    if (repairLater) {
        reader.SetShapeProcessFlags(ShapeProcess::OperationsFlags()); // no repairs while translating
    }
    occ::handle<TDocStd_Document> xcaf;
    occ::handle<XCAFApp_Application> application = XCAFApp_Application::GetApplication();
    application->NewDocument("MDTV-XCAF", xcaf);
    // Translating alone is quick (82 ms of 1 s on the nose cone); repairs are the rest.
    occ::handle<MCADProgress> progress = new MCADProgress(callbacks, 0.5, repairLater ? 0.05 : 0.5);
    bool transferred = reader.Transfer(xcaf, progress->Start());
    times.translateMilliseconds = lap(start);
    if (MCADIsCancelled(callbacks)) {
        application->Close(xcaf);
        *status = MCADStatusCancelled;
        return nullptr;
    }
    if (!transferred) {
        application->Close(xcaf);
        *status = MCADStatusInvalidFile;
        return nullptr;
    }

    occ::handle<XCAFDoc_ShapeTool> shapeTool = XCAFDoc_DocumentTool::ShapeTool(xcaf->Main());
    if (repairLater) {
        // The reader filled in its default repair settings while translating.
        bool repaired = repair.repair(reader.ChangeReader().WS()->TransferReader()->TransientProcess(),
                                      reader.ChangeReader().GetShapeFixParameters(), callbacks, 0.55, 0.45);
        times.repairMilliseconds = lap(start);
        if (MCADIsCancelled(callbacks)) {
            application->Close(xcaf);
            *status = MCADStatusCancelled;
            return nullptr;
        }
        if (!repaired) {
            application->Close(xcaf);
            *status = MCADStatusOK;
            return nullptr;
        }
        times.repairedInParallel = true;
    }

    auto *document = new MCADDocument();
    document->lengthUnit = lengthUnit;
    NCollection_Sequence<TDF_Label> roots;
    shapeTool->GetFreeShapes(roots);
    std::unique_ptr<MCADExtrasReader> extrasReader;
    if (extras) extrasReader = std::make_unique<MCADExtrasReader>(xcaf, *document, reader.ChangeReader().StepModel());
    PartCollector collector(shapeTool, repair, *document, extrasReader.get());
    std::vector<TDF_Label> rootLabels;
    for (const TDF_Label &root : roots) {
        rootLabels.push_back(root);
        collector.visit(root, TopLoc_Location(), nameOf(root), MCADNoAssembly);
    }
    if (extrasReader) extrasReader->finish(reader, rootLabels);
    application->Close(xcaf); // the shapes stay alive through their handles
    times.collectMilliseconds = lap(start);
    document->translation = times;

    if (document->parts.empty()) {
        delete document;
        *status = MCADStatusNoGeometry;
        return nullptr;
    }
    *status = MCADStatusOK;
    return document;
}

} // namespace

extern "C" MCADDocument *MCADReadSTEP(const char *path, bool parallelRepair, bool extras, MCADCallbacks callbacks, MCADStatus *status) {
    MCADSilenceMessages();
    try {
        std::lock_guard<std::mutex> lock(MCADTranslationMutex());
        if (MCADIsCancelled(callbacks)) {
            *status = MCADStatusCancelled;
            return nullptr;
        }
        MCADDocument *document = translate(path, callbacks, parallelRepair, extras, status);
        if (document == nullptr && *status == MCADStatusOK) {
            // The solids couldn't be repaired separately: read again, repairing as the translator does.
            document = translate(path, callbacks, false, extras, status);
        }
        return document;
    } catch (const Standard_Failure &) {
        *status = MCADStatusInvalidFile;
    } catch (...) {
        *status = MCADStatusInvalidFile;
    }
    return nullptr;
}

extern "C" MCADCounts MCADGetCounts(const MCADDocument *document) {
    return {document->parts.size(), document->shapes.size(), document->faceCount(),
            document->nodeCount, document->triangleCount, document->borderSegmentCount,
            document->assemblies.size()};
}

extern "C" MCADTranslation MCADGetTranslation(const MCADDocument *document) {
    return document->translation;
}

extern "C" const char *MCADLengthUnit(const MCADDocument *document) {
    return document->lengthUnit.c_str();
}

extern "C" const char *MCADPartName(const MCADDocument *document, size_t part) {
    return document->parts[part].name.c_str();
}

extern "C" uint32_t MCADPartShape(const MCADDocument *document, size_t part) {
    return document->parts[part].shape;
}

extern "C" void MCADPartPlacement(const MCADDocument *document, size_t part, double matrix[12]) {
    const gp_Trsf &placement = document->parts[part].placement;
    for (int row = 0; row < 3; row++) {
        for (int column = 0; column < 4; column++) {
            matrix[row * 4 + column] = placement.Value(row + 1, column + 1);
        }
    }
}

extern "C" uint32_t MCADPartAssembly(const MCADDocument *document, size_t part) {
    return document->parts[part].assembly;
}

extern "C" const char *MCADAssemblyName(const MCADDocument *document, size_t assembly) {
    return document->assemblies[assembly].name.c_str();
}

extern "C" uint32_t MCADAssemblyParent(const MCADDocument *document, size_t assembly) {
    return document->assemblies[assembly].parent;
}

extern "C" bool MCADShapeVolume(const MCADDocument *document, size_t shape, double *volume) {
    try {
        const MCADShape &found = document->shapes[shape];
        if (!found.isSolid) {
            return false;
        }
        GProp_GProps properties;
        BRepGProp::VolumeProperties(found.base, properties, true); // closed shells only
        *volume = std::abs(properties.Mass());
        return *volume > 0;
    } catch (...) {
        return false;
    }
}

extern "C" bool MCADPartMassProperties(const MCADDocument *document, size_t part, MCADMassProperties *result) {
    try {
        const MCADPart &found = document->parts[part];
        const MCADShape &shape = document->shapes[found.shape];
        if (!shape.isSolid) {
            return false;
        }
        TopoDS_Shape placed = shape.base.Moved(TopLoc_Location(found.placement));
        GProp_GProps properties;
        BRepGProp::VolumeProperties(placed, properties, true); // closed shells only
        double mass = properties.Mass();
        if (std::abs(mass) <= 0) {
            return false;
        }
        // A mirrored placement turns the solid inside out: its sums come out negative.
        double sign = mass < 0 ? -1 : 1;
        result->volume = mass * sign;
        gp_Pnt center = properties.CentreOfMass();
        result->center[0] = center.X();
        result->center[1] = center.Y();
        result->center[2] = center.Z();
        gp_Mat inertia = properties.MatrixOfInertia();
        for (int row = 0; row < 3; row++) {
            for (int column = 0; column < 3; column++) {
                result->inertia[row * 3 + column] = sign * inertia.Value(row + 1, column + 1);
            }
        }
        return true;
    } catch (...) {
        return false;
    }
}

extern "C" bool MCADShapeFaceArea(const MCADDocument *document, size_t shape, size_t face, double *area) {
    try {
        const MCADShape &found = document->shapes[shape];
        if (face >= found.faces.size()) {
            return false;
        }
        GProp_GProps properties;
        BRepGProp::SurfaceProperties(found.faces[face], properties);
        *area = std::abs(properties.Mass());
        return *area > 0;
    } catch (...) {
        return false;
    }
}

extern "C" void MCADRelease(MCADDocument *document) {
    delete document;
}
