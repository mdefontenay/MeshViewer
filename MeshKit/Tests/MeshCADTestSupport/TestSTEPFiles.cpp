#include "MeshCADTestSupport.h"

#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepPrimAPI_MakeCylinder.hxx>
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
        bool written = writer.Transfer(document, STEPControl_AsIs) && writer.Write(path) == IFSelect_RetDone;
        application->Close(document);
        return written;
    } catch (...) {
        return false;
    }
}

} // namespace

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
