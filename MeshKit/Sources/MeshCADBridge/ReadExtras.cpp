// Colors, layers, materials, names, part numbers, header data and saved views of a STEP file
// (DESIGN.md §5.3). Used only when the app opens a file: previews never come here.

#include "ReadExtras.hpp"

#include <HeaderSection_FileDescription.hxx>
#include <HeaderSection_FileName.hxx>
#include <NCollection_IndexedMap.hxx>
#include <NCollection_Sequence.hxx>
#include <Quantity_ColorRGBA.hxx>
#include <STEPCAFControl_Reader.hxx>
#include <STEPConstruct_UnitContext.hxx>
#include <StepBasic_ConversionBasedUnitAndMassUnit.hxx>
#include <StepBasic_DerivedUnit.hxx>
#include <StepBasic_DerivedUnitElement.hxx>
#include <StepBasic_MeasureWithUnit.hxx>
#include <StepBasic_NamedUnit.hxx>
#include <StepBasic_SiUnitAndMassUnit.hxx>
#include <StepRepr_MeasureRepresentationItem.hxx>
#include <StepBasic_Product.hxx>
#include <StepBasic_ProductDefinition.hxx>
#include <StepBasic_ProductDefinitionFormation.hxx>
#include <StepData_StepModel.hxx>
#include <TCollection_AsciiString.hxx>
#include <TCollection_HAsciiString.hxx>
#include <TDataStd_Name.hxx>
#include <TDataStd_NamedData.hxx>
#include <TDataStd_TreeNode.hxx>
#include <TopExp_Explorer.hxx>
#include <TopTools_ShapeMapHasher.hxx>
#include <XCAFDoc.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_View.hxx>
#include <XCAFDoc_ViewTool.hxx>
#include <XCAFView_Object.hxx>

#include <array>
#include <map>

namespace {

std::string utf8(const TCollection_ExtendedString &text) {
    return TCollection_AsciiString(text).ToCString();
}

std::string nameOf(const TDF_Label &label) {
    occ::handle<TDataStd_Name> name;
    if (label.IsNull() || !label.FindAttribute(TDataStd_Name::GetID(), name)) {
        return {};
    }
    return utf8(name->Get());
}

std::string text(const occ::handle<TCollection_HAsciiString> &string) {
    return string.IsNull() ? std::string() : std::string(string->ToCString());
}

/// A string of the product metadata (`STEPCAFControl_Reader::SetProductMetaMode`) on a label.
std::string namedString(const TDF_Label &label, const char *key) {
    occ::handle<TDataStd_NamedData> data;
    if (label.IsNull() || !label.FindAttribute(TDataStd_NamedData::GetID(), data) || !data->HasString(key)) {
        return {};
    }
    return utf8(data->GetString(key));
}

/// sRGB and opacity of the color set on a label (surface style first), if any.
bool colorOf(const TDF_Label &label, float rgba[4]) {
    if (label.IsNull()) {
        return false;
    }
    for (XCAFDoc_ColorType type : {XCAFDoc_ColorSurf, XCAFDoc_ColorGen}) {
        Quantity_ColorRGBA color;
        if (XCAFDoc_ColorTool::GetColor(label, type, color)) {
            double r, g, b;
            color.GetRGB().Values(r, g, b, Quantity_TOC_sRGB);
            rgba[0] = float(r);
            rgba[1] = float(g);
            rgba[2] = float(b);
            rgba[3] = color.Alpha();
            return true;
        }
    }
    return false;
}

/// How many kg/m³ one unit of the density OpenCASCADE reports is, from the file's own mass unit.
/// The reader turns a density into "grams per cubic millimeter if the mass unit were kilograms"
/// (it divides by the length unit cubed and multiplies by 1000, and only converts mass units that
/// aren't SI), so a file in kg/m³ reads as 0.00785 for steel and one in g/cm³ as 7.85. Worked out
/// from the first density with a derived unit: kilograms 10⁶, grams and every other mass unit 10³
/// (its factor is in grams already). A file with no derived unit is read as it is: kg/m³ (1).
double densityRatio(const occ::handle<StepData_StepModel> &model) {
    if (model.IsNull()) {
        return 1;
    }
    for (int i = 1; i <= model->NbEntities(); i++) {
        occ::handle<StepRepr_MeasureRepresentationItem> item = occ::down_cast<StepRepr_MeasureRepresentationItem>(model->Value(i));
        if (item.IsNull() || item->Measure().IsNull()) {
            continue;
        }
        StepBasic_Unit unit = item->Measure()->UnitComponent();
        if (unit.IsNull() || unit.DerivedUnit().IsNull()) {
            continue;
        }
        occ::handle<StepBasic_DerivedUnit> derived = unit.DerivedUnit();
        for (int e = 1; e <= derived->NbElements(); e++) {
            occ::handle<StepBasic_NamedUnit> named = derived->ElementsValue(e)->Unit();
            if (named.IsNull()) {
                continue;
            }
            if (named->IsKind(STANDARD_TYPE(StepBasic_ConversionBasedUnitAndMassUnit))) {
                return 1e3;
            }
            occ::handle<StepBasic_SiUnitAndMassUnit> si = occ::down_cast<StepBasic_SiUnitAndMassUnit>(named);
            if (!si.IsNull()) {
                double kilograms = 1e-3 * (si->HasPrefix() ? STEPConstruct_UnitContext::ConvertSiPrefix(si->Prefix()) : 1.);
                return kilograms * 1e6;
            }
        }
    }
    return 1;
}

} // namespace

MCADExtrasReader::MCADExtrasReader(const occ::handle<TDocStd_Document> &document, MCADDocument &target,
                                   const occ::handle<StepData_StepModel> &stepModel)
    : document(document), target(target), stepModel(stepModel) {
    colors = XCAFDoc_DocumentTool::ColorTool(document->Main());
    layers = XCAFDoc_DocumentTool::LayerTool(document->Main());
    materials = XCAFDoc_DocumentTool::MaterialTool(document->Main());
    target.hasExtras = true;
}

const std::unordered_map<const void *, TDF_Label> &MCADExtrasReader::subLabelsOf(const TDF_Label &product) {
    auto found = subLabels.find(product.Tag());
    if (found != subLabels.end()) {
        return found->second;
    }
    std::unordered_map<const void *, TDF_Label> &map = subLabels[product.Tag()];
    NCollection_Sequence<TDF_Label> labels;
    XCAFDoc_ShapeTool::GetSubShapes(product, labels);
    for (const TDF_Label &label : labels) {
        TopoDS_Shape shape = XCAFDoc_ShapeTool::GetShape(label);
        if (!shape.IsNull()) {
            map[shape.TShape().get()] = label;
        }
    }
    return map;
}

int32_t MCADExtrasReader::materialOf(const TDF_Label &label) {
    if (label.IsNull()) {
        return -1;
    }
    occ::handle<TDataStd_TreeNode> node;
    if (!label.FindAttribute(XCAFDoc::MaterialRefGUID(), node) || !node->HasFather()) {
        return -1;
    }
    occ::handle<TCollection_HAsciiString> name, description, densityName, densityType;
    double density = 0;
    if (!XCAFDoc_MaterialTool::GetMaterial(node->Father()->Label(), name, description, density, densityName,
                                           densityType)
        || text(name).empty()) {
        return -1;
    }
    if (densityScale < 0) {
        densityScale = densityRatio(stepModel); // once, when the first material turns up
    }
    MCADMaterialInfo info{text(name), text(description), density * densityScale};
    std::string key = info.name + "\n" + std::to_string(info.density);
    auto found = materialNumbers.find(key);
    if (found != materialNumbers.end()) {
        return found->second;
    }
    int32_t number = int32_t(target.materials.size());
    target.materials.push_back(info);
    materialNumbers[key] = number;
    return number;
}

MCADPartExtras MCADExtrasReader::partExtras(const TDF_Label &component, const TDF_Label &product,
                                            const TDF_Label &solid, bool looseFaces, uint32_t solidIndex) {
    MCADPartExtras extras;
    extras.instanceKey = (uint64_t(uint32_t(product.Tag())) << 32) | (looseFaces ? UINT32_MAX : solidIndex);
    // The most specific label first: the instance, the solid, the product.
    const TDF_Label chain[3] = {component, solid, product};

    for (const TDF_Label &label : chain) {
        if (colorOf(label, extras.color)) {
            extras.hasColor = true;
            break;
        }
    }
    if (!extras.hasColor && !solid.IsNull()) {
        // No color on the part itself: the faces' most common one.
        std::map<std::array<float, 4>, int> counts;
        for (TopExp_Explorer it(XCAFDoc_ShapeTool::GetShape(solid), TopAbs_FACE); it.More(); it.Next()) {
            auto found = subLabelsOf(product).find(it.Current().TShape().get());
            float rgba[4];
            if (found != subLabelsOf(product).end() && colorOf(found->second, rgba)) {
                counts[{rgba[0], rgba[1], rgba[2], rgba[3]}]++;
            }
        }
        int best = 0;
        for (const auto &[color, count] : counts) {
            if (count > best) {
                best = count;
                std::copy(color.begin(), color.end(), extras.color);
                extras.hasColor = true;
            }
        }
    }

    // Hidden in the CAD program: its own style, or every layer it's on is off.
    bool onLayer = false, onVisibleLayer = false, styleHidden = false;
    for (const TDF_Label &label : chain) {
        if (label.IsNull()) {
            continue;
        }
        if (!XCAFDoc_ColorTool::IsVisible(label)) {
            styleHidden = true;
        }
        NCollection_Sequence<TDF_Label> layerLabels;
        if (layers->GetLayers(label, layerLabels)) {
            for (const TDF_Label &layer : layerLabels) {
                TCollection_ExtendedString layerName;
                layers->GetLayer(layer, layerName);
                if (extras.layer.empty()) extras.layer = utf8(layerName);
                onLayer = true;
                if (layers->IsVisible(layer)) onVisibleLayer = true;
            }
        }
        if (extras.material < 0) extras.material = materialOf(label);
    }
    extras.hidden = styleHidden || (onLayer && !onVisibleLayer);

    for (const TDF_Label &label : {product, component}) {
        if (extras.partNumber.empty()) extras.partNumber = namedString(label, "ProductID");
        if (extras.description.empty()) extras.description = namedString(label, "Description");
        if (extras.productName.empty()) extras.productName = namedString(label, "ProductName");
    }
    return extras;
}

std::vector<std::string> MCADExtrasReader::faceNames(const TDF_Label &product, const TopoDS_Shape &translated,
                                                     bool looseFaces) {
    const auto &subs = subLabelsOf(product);
    if (subs.empty()) {
        return {};
    }
    NCollection_IndexedMap<TopoDS_Shape, TopTools_ShapeMapHasher> faces;
    for (TopExp_Explorer it(translated, TopAbs_FACE, looseFaces ? TopAbs_SOLID : TopAbs_SHAPE); it.More(); it.Next()) {
        faces.Add(it.Current());
    }
    std::vector<std::string> names;
    bool any = false;
    for (int f = 1; f <= faces.Extent(); f++) {
        auto found = subs.find(faces(f).TShape().get());
        names.push_back(found == subs.end() ? std::string() : nameOf(found->second));
        any = any || !names.back().empty();
    }
    return any ? names : std::vector<std::string>();
}

void MCADExtrasReader::finish(STEPCAFControl_Reader &reader, const std::vector<TDF_Label> &roots) {
    // How many times each product's solid is used.
    std::unordered_map<uint64_t, uint32_t> counts;
    for (const MCADPart &part : target.parts) counts[part.extras.instanceKey]++;
    for (MCADPart &part : target.parts) part.extras.repeats = counts[part.extras.instanceKey];

    auto add = [&](const char *key, const std::string &value) {
        if (!value.empty()) target.metadata.push_back({key, value});
    };
    const occ::handle<StepData_StepModel> &model = reader.ChangeReader().StepModel();
    occ::handle<HeaderSection_FileName> fileName;
    if (!model.IsNull()) {
        fileName = occ::down_cast<HeaderSection_FileName>(model->HeaderEntity(STANDARD_TYPE(HeaderSection_FileName)));
    }
    if (!fileName.IsNull()) {
        auto joined = [](int count, auto value) {
            std::string all;
            for (int i = 1; i <= count; i++) {
                std::string one = text(value(i));
                if (one.empty()) continue;
                all += (all.empty() ? "" : ", ") + one;
            }
            return all;
        };
        add("name", text(fileName->Name()));
        add("author", joined(fileName->NbAuthor(), [&](int i) { return fileName->AuthorValue(i); }));
        add("company", joined(fileName->NbOrganization(), [&](int i) { return fileName->OrganizationValue(i); }));
        add("date", text(fileName->TimeStamp()));
        std::string software = text(fileName->OriginatingSystem());
        std::string preprocessor = text(fileName->PreprocessorVersion());
        add("software", software.empty() ? preprocessor : software);
    }
    add("units", target.lengthUnit);

    // The revision of the top product: its formation's id.
    std::string rootNumber = roots.empty() ? std::string() : namedString(roots[0], "ProductID");
    if (!rootNumber.empty() && !model.IsNull()) {
        for (int i = 1; i <= model->NbEntities(); i++) {
            occ::handle<StepBasic_ProductDefinition> definition = occ::down_cast<StepBasic_ProductDefinition>(model->Value(i));
            if (definition.IsNull() || definition->Formation().IsNull() || definition->Formation()->OfProduct().IsNull()) {
                continue;
            }
            if (text(definition->Formation()->OfProduct()->Id()) == rootNumber) {
                add("revision", text(definition->Formation()->Id()));
                break;
            }
        }
    }

    occ::handle<XCAFDoc_ViewTool> viewTool = XCAFDoc_DocumentTool::ViewTool(document->Main());
    NCollection_Sequence<TDF_Label> viewLabels;
    if (!viewTool.IsNull()) viewTool->GetViewLabels(viewLabels);
    for (const TDF_Label &label : viewLabels) {
        occ::handle<XCAFDoc_View> view;
        if (!label.FindAttribute(XCAFDoc_View::GetID(), view)) continue;
        occ::handle<XCAFView_Object> object = view->GetObject();
        if (object.IsNull()) continue;
        MCADSavedView saved;
        saved.name = text(object->Name());
        if (saved.name.empty()) saved.name = nameOf(label);
        gp_Dir direction = object->ViewDirection(), up = object->UpDirection();
        saved.direction[0] = direction.X(); saved.direction[1] = direction.Y(); saved.direction[2] = direction.Z();
        saved.up[0] = up.X(); saved.up[1] = up.Y(); saved.up[2] = up.Z();
        target.views.push_back(saved);
    }
}

// MARK: - C API

extern "C" bool MCADHasExtras(const MCADDocument *document) {
    return document->hasExtras;
}

extern "C" MCADPartInfo MCADGetPartInfo(const MCADDocument *document, size_t part) {
    const MCADPartExtras &e = document->parts[part].extras;
    MCADPartInfo info = {e.hasColor, {e.color[0], e.color[1], e.color[2], e.color[3]}, e.hidden, e.material, e.repeats};
    return info;
}

extern "C" const char *MCADPartLayer(const MCADDocument *document, size_t part) {
    return document->parts[part].extras.layer.c_str();
}

extern "C" const char *MCADPartNumber(const MCADDocument *document, size_t part) {
    return document->parts[part].extras.partNumber.c_str();
}

extern "C" const char *MCADPartDescription(const MCADDocument *document, size_t part) {
    return document->parts[part].extras.description.c_str();
}

extern "C" const char *MCADFaceName(const MCADDocument *document, size_t shape, size_t face) {
    const std::vector<std::string> &names = document->shapes[shape].faceNames;
    return face < names.size() ? names[face].c_str() : "";
}

extern "C" size_t MCADMaterialCount(const MCADDocument *document) { return document->materials.size(); }
extern "C" const char *MCADMaterialName(const MCADDocument *document, size_t material) {
    return document->materials[material].name.c_str();
}
extern "C" const char *MCADMaterialDescription(const MCADDocument *document, size_t material) {
    return document->materials[material].description.c_str();
}
extern "C" double MCADMaterialDensity(const MCADDocument *document, size_t material) {
    return document->materials[material].density;
}

extern "C" size_t MCADMetadataCount(const MCADDocument *document) { return document->metadata.size(); }
extern "C" const char *MCADMetadataKey(const MCADDocument *document, size_t index) {
    return document->metadata[index].first.c_str();
}
extern "C" const char *MCADMetadataValue(const MCADDocument *document, size_t index) {
    return document->metadata[index].second.c_str();
}

extern "C" size_t MCADViewCount(const MCADDocument *document) { return document->views.size(); }
extern "C" const char *MCADViewName(const MCADDocument *document, size_t view) {
    return document->views[view].name.c_str();
}
extern "C" void MCADViewDirections(const MCADDocument *document, size_t view, double result[6]) {
    for (int i = 0; i < 3; i++) {
        result[i] = document->views[view].direction[i];
        result[3 + i] = document->views[view].up[i];
    }
}
