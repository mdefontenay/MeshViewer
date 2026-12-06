#include "MeshCADTestSupport.h"

#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepPrimAPI_MakeCylinder.hxx>
#include <BRepPrimAPI_MakeSphere.hxx>
#include <Quantity_ColorRGBA.hxx>
#include <TCollection_HAsciiString.hxx>
#include <TopExp_Explorer.hxx>
#include <TopoDS.hxx>
#include <XCAFDoc_ColorTool.hxx>
#include <XCAFDoc_LayerTool.hxx>
#include <XCAFDoc_MaterialTool.hxx>

#include <fstream>
#include <sstream>
#include <STEPCAFControl_Writer.hxx>
#include <Standard_Failure.hxx>
#include <TDataStd_Name.hxx>
#include <TDocStd_Document.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>
#include <gp_Pnt.hxx>
#include <gp_Trsf.hxx>
#include <gp_Vec.hxx>

namespace {

/// Makes an XCAF document, lets `fill` add shapes, writes it as STEP.
template <typename Fill>
bool writeSTEP(const char *path, Fill fill) {
    try {
        occ::handle<XCAFApp_Application> application = XCAFApp_Application::GetApplication();
        occ::handle<TDocStd_Document> document;
        application->NewDocument("MDTV-XCAF", document);
        fill(XCAFDoc_DocumentTool::ShapeTool(document->Main()));
        STEPCAFControl_Writer writer;
        writer.SetColorMode(true);
        writer.SetNameMode(true);
        writer.SetLayerMode(true);
        writer.SetMaterialMode(true);
        bool written = writer.Transfer(document, STEPControl_AsIs) && writer.Write(path) == IFSelect_RetDone;
        application->Close(document);
        return written;
    } catch (...) {
        return false;
    }
}

/// Like `writeSTEP`, but `fill` gets the whole document (colors, layers, materials).
template <typename Fill>
bool writeDocument(const char *path, Fill fill) {
    try {
        occ::handle<XCAFApp_Application> application = XCAFApp_Application::GetApplication();
        occ::handle<TDocStd_Document> document;
        application->NewDocument("MDTV-XCAF", document);
        fill(document->Main());
        STEPCAFControl_Writer writer;
        writer.SetColorMode(true);
        writer.SetNameMode(true);
        writer.SetLayerMode(true);
        writer.SetMaterialMode(true);
        bool written = writer.Transfer(document, STEPControl_AsIs) && writer.Write(path) == IFSelect_RetDone;
        application->Close(document);
        return written;
    } catch (...) {
        return false;
    }
}

TDF_Label addNamed(const occ::handle<XCAFDoc_ShapeTool> &shapes, const TopoDS_Shape &shape, const char *name) {
    TDF_Label label = shapes->AddShape(shape, false);
    TDataStd_Name::Set(label, TCollection_ExtendedString(name, true));
    return label;
}

void setMaterial(const TDF_Label &main, const TDF_Label &label, const char *name, double gramsPerCubicCentimeter) {
    XCAFDoc_DocumentTool::MaterialTool(main)->SetMaterial(
        label, new TCollection_HAsciiString(name), new TCollection_HAsciiString(""), gramsPerCubicCentimeter,
        new TCollection_HAsciiString("density"), new TCollection_HAsciiString("DENSITY_MEASURE"));
}

} // namespace

/// OpenCASCADE's writer leaves faces unnamed: name the first one in the text, as CAD programs do.
static bool nameFirstFace(const char *path, const char *name) {
    std::ifstream in(path);
    std::stringstream text;
    text << in.rdbuf();
    std::string content = text.str();
    size_t at = content.find("ADVANCED_FACE('',");
    if (at == std::string::npos) return false;
    content.replace(at, 17, std::string("ADVANCED_FACE('") + name + "',");
    std::ofstream(path) << content;
    return true;
}

extern "C" bool MCADTestWriteStyled(const char *path) {
    return writeDocument(path, [](const TDF_Label &main) {
        occ::handle<XCAFDoc_ShapeTool> shapes = XCAFDoc_DocumentTool::ShapeTool(main);
        occ::handle<XCAFDoc_ColorTool> colors = XCAFDoc_DocumentTool::ColorTool(main);
        occ::handle<XCAFDoc_LayerTool> layers = XCAFDoc_DocumentTool::LayerTool(main);

        TDF_Label box = addNamed(shapes, BRepPrimAPI_MakeBox(10, 20, 30).Shape(), "Steel Box");
        colors->SetColor(box, Quantity_ColorRGBA(Quantity_Color(1, 0, 0, Quantity_TOC_sRGB), 1), XCAFDoc_ColorSurf);
        setMaterial(main, box, "Steel", 7.85);
        layers->SetLayer(box, TCollection_ExtendedString("Frame", true));

        TDF_Label ball = addNamed(shapes, BRepPrimAPI_MakeSphere(5).Shape(), "Glass Ball");
        colors->SetColor(ball, Quantity_ColorRGBA(Quantity_Color(0, 0, 1, Quantity_TOC_sRGB), 0.4f), XCAFDoc_ColorSurf);
        setMaterial(main, ball, "Glass", 2.5);

        TDF_Label secret = addNamed(shapes, BRepPrimAPI_MakeBox(5, 5, 5).Shape(), "Secret Box");
        layers->SetLayer(secret, TCollection_ExtendedString("Hidden", true));
        layers->SetVisibility(layers->FindLayer(TCollection_ExtendedString("Hidden", true)), false);

        TDF_Label bolt = addNamed(shapes, BRepPrimAPI_MakeCylinder(1, 4).Shape(), "Bolt");
        TDF_Label rig = shapes->NewShape();
        TDataStd_Name::Set(rig, TCollection_ExtendedString("Rig", true));
        for (int i = 0; i < 3; i++) {
            gp_Trsf moved;
            moved.SetTranslation(gp_Vec(100 + 10 * i, 0, 0));
            shapes->AddComponent(rig, bolt, TopLoc_Location(moved));
        }
        shapes->UpdateAssemblies();
    }) && nameFirstFace(path, "inlet");
}

extern "C" bool MCADTestWriteMassParts(const char *path) {
    return writeDocument(path, [](const TDF_Label &main) {
        occ::handle<XCAFDoc_ShapeTool> shapes = XCAFDoc_DocumentTool::ShapeTool(main);
        TDF_Label steel = addNamed(shapes, BRepPrimAPI_MakeBox(gp_Pnt(0, 0, 0), 10, 20, 30).Shape(), "Steel Box");
        setMaterial(main, steel, "Steel", 7.85);
        TDF_Label ball = addNamed(shapes, BRepPrimAPI_MakeSphere(gp_Pnt(100, 0, 0), 10).Shape(), "Aluminium Sphere");
        setMaterial(main, ball, "Aluminium", 2.7);
        TDF_Label left = addNamed(shapes, BRepPrimAPI_MakeBox(gp_Pnt(200, 0, 0), 10, 10, 10).Shape(), "Left Cube");
        setMaterial(main, left, "Resin", 1);
        TDF_Label right = addNamed(shapes, BRepPrimAPI_MakeBox(gp_Pnt(230, 0, 0), 10, 10, 10).Shape(), "Right Cube");
        setMaterial(main, right, "Resin", 1);
        addNamed(shapes, BRepPrimAPI_MakeBox(gp_Pnt(300, 0, 0), 10, 10, 10).Shape(), "Bare Cube");
    });
}

extern "C" bool MCADTestWriteCylinder(const char *path) {
    return writeSTEP(path, [](const occ::handle<XCAFDoc_ShapeTool> &shapes) {
        TDF_Label label = shapes->AddShape(BRepPrimAPI_MakeCylinder(5, 10).Shape(), false);
        TDataStd_Name::Set(label, TCollection_ExtendedString("Cylinder", true));
    });
}

extern "C" bool MCADTestWriteTwoCopies(const char *path) {
    return writeSTEP(path, [](const occ::handle<XCAFDoc_ShapeTool> &shapes) {
        TDF_Label block = shapes->AddShape(BRepPrimAPI_MakeBox(10, 10, 10).Shape(), false);
        TDataStd_Name::Set(block, TCollection_ExtendedString("Block", true));
        TDF_Label assembly = shapes->NewShape();
        TDataStd_Name::Set(assembly, TCollection_ExtendedString("Assembly", true));
        gp_Trsf moved;
        moved.SetTranslation(gp_Vec(100, 0, 0));
        shapes->AddComponent(assembly, block, TopLoc_Location());
        shapes->AddComponent(assembly, block, TopLoc_Location(moved));
        shapes->UpdateAssemblies();
    });
}

extern "C" bool MCADTestWriteTwoBoxes(const char *path) {
    try {
        occ::handle<XCAFApp_Application> application = XCAFApp_Application::GetApplication();
        occ::handle<TDocStd_Document> document;
        application->NewDocument("MDTV-XCAF", document);
        occ::handle<XCAFDoc_ShapeTool> shapes = XCAFDoc_DocumentTool::ShapeTool(document->Main());

        TDF_Label a = shapes->AddShape(BRepPrimAPI_MakeBox(gp_Pnt(0, 0, 0), 10, 20, 30).Shape(), false);
        TDataStd_Name::Set(a, TCollection_ExtendedString("Boîte A", true)); // UTF-8
        TDF_Label b = shapes->AddShape(BRepPrimAPI_MakeBox(gp_Pnt(20, 0, 0), 5, 5, 5).Shape(), false);
        TDataStd_Name::Set(b, TCollection_ExtendedString("Box B", true));

        STEPCAFControl_Writer writer;
        bool written = writer.Transfer(document, STEPControl_AsIs) && writer.Write(path) == IFSelect_RetDone;
        application->Close(document);
        return written;
    } catch (...) {
        return false;
    }
}
