// What a STEP file holds beyond its shapes, read only when asked (DESIGN.md §5.3): colors with
// opacity, layers, hidden parts, materials, face names, part numbers, header data, saved views.

#pragma once

#include "CADDocument.hpp"

#include <TDF_Label.hxx>
#include <TDocStd_Document.hxx>
#include <TopoDS_Shape.hxx>
#include <XCAFDoc_ColorTool.hxx>
#include <XCAFDoc_LayerTool.hxx>
#include <XCAFDoc_MaterialTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>

#include <StepData_StepModel.hxx>

#include <string>
#include <unordered_map>
#include <vector>

class STEPCAFControl_Reader;
class StepData_StepModel;

class MCADExtrasReader {
public:
    MCADExtrasReader(const occ::handle<TDocStd_Document> &document, MCADDocument &target,
                     const occ::handle<StepData_StepModel> &stepModel);

    /// The part made of `solid` (a sub-shape label of `product`, or null; null for the loose
    /// faces), in the component `component` (or null at the top).
    MCADPartExtras partExtras(const TDF_Label &component, const TDF_Label &product, const TDF_Label &solid,
                              bool looseFaces, uint32_t solidIndex);

    /// The names of a translated shape's faces, in the order `makeShape` lists them; empty if none is named.
    std::vector<std::string> faceNames(const TDF_Label &product, const TopoDS_Shape &translated, bool looseFaces);

    /// Header data, saved views and the repeat counts, once every part is collected.
    void finish(STEPCAFControl_Reader &reader, const std::vector<TDF_Label> &roots);

private:
    occ::handle<TDocStd_Document> document;
    MCADDocument &target;
    occ::handle<StepData_StepModel> stepModel;
    /// kg/m³ per unit of the document's density (`densityRatio`); negative until needed.
    double densityScale = -1;
    occ::handle<XCAFDoc_ColorTool> colors;
    occ::handle<XCAFDoc_LayerTool> layers;
    occ::handle<XCAFDoc_MaterialTool> materials;
    /// Per product (label tag): its sub-shapes' labels by geometry.
    std::unordered_map<int, std::unordered_map<const void *, TDF_Label>> subLabels;
    std::unordered_map<std::string, int32_t> materialNumbers;

    const std::unordered_map<const void *, TDF_Label> &subLabelsOf(const TDF_Label &product);
    int32_t materialOf(const TDF_Label &label);
};
