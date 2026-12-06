// Writes the exact shapes back to STEP with the Edit tool's transforms, the parts' names and
// colors (DESIGN.md §8.11). Each part is a copy of its shape moved where it's shown, so copies
// renamed differently keep their own names and mirrored parts stay valid solids.

#include "CADDocument.hpp"

#include <BRepBuilderAPI_Transform.hxx>
#include <IFSelect_ReturnStatus.hxx>
#include <Quantity_Color.hxx>
#include <STEPCAFControl_Writer.hxx>
#include <Standard_Failure.hxx>
#include <TCollection_ExtendedString.hxx>
#include <TDataStd_Name.hxx>
#include <TDocStd_Document.hxx>
#include <XCAFApp_Application.hxx>
#include <XCAFDoc_ColorTool.hxx>
#include <XCAFDoc_DocumentTool.hxx>
#include <XCAFDoc_ShapeTool.hxx>

namespace {

gp_Trsf trsf(const double m[12]) {
    gp_Trsf t;
    t.SetValues(m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8], m[9], m[10], m[11]);
    return t;
}

MCADStatus write(const MCADDocument *document, const char *path, const MCADExportPart *parts, size_t count,
                 MCADCallbacks callbacks) {
    occ::handle<XCAFApp_Application> application = XCAFApp_Application::GetApplication();
    occ::handle<TDocStd_Document> xcaf;
    application->NewDocument("MDTV-XCAF", xcaf);
    XCAFDoc_DocumentTool::SetLengthUnit(xcaf, 0.001); // millimeters, like the shapes
    occ::handle<XCAFDoc_ShapeTool> shapeTool = XCAFDoc_DocumentTool::ShapeTool(xcaf->Main());
    occ::handle<XCAFDoc_ColorTool> colorTool = XCAFDoc_DocumentTool::ColorTool(xcaf->Main());

    for (size_t i = 0; i < count; i++) {
        if (MCADIsCancelled(callbacks)) {
            application->Close(xcaf);
            return MCADStatusCancelled;
        }
        const MCADExportPart &item = parts[i];
        const MCADPart &part = document->parts[item.part];
        // Where it's shown: the edit after the file's placement, applied to a copy of the geometry.
        gp_Trsf placed = trsf(item.edit) * part.placement;
        BRepBuilderAPI_Transform moved(document->shapes[part.shape].base, placed, true);
        TDF_Label label = shapeTool->AddShape(moved.Shape(), false);
        TDataStd_Name::Set(label, TCollection_ExtendedString(item.name, true));
        colorTool->SetColor(label, Quantity_Color(item.color[0], item.color[1], item.color[2], Quantity_TOC_sRGB),
                            XCAFDoc_ColorSurf);
        MCADReport(callbacks, 0.6 * double(i + 1) / double(count));
    }

    STEPCAFControl_Writer writer;
    writer.SetNameMode(true);
    writer.SetColorMode(true);
    writer.SetLayerMode(false);
    writer.SetPropsMode(false);
    bool transferred = writer.Transfer(xcaf, STEPControl_AsIs);
    MCADReport(callbacks, 0.8);
    bool written = transferred && writer.Write(path) == IFSelect_RetDone;
    application->Close(xcaf);
    MCADReport(callbacks, 1);
    return written ? MCADStatusOK : MCADStatusInvalidFile;
}

} // namespace

extern "C" MCADStatus MCADWriteSTEP(const MCADDocument *document, const char *path, const MCADExportPart *parts,
                                    size_t count, MCADCallbacks callbacks) {
    MCADSilenceMessages();
    try {
        std::lock_guard<std::mutex> lock(MCADTranslationMutex());
        return write(document, path, parts, count, callbacks);
    } catch (const Standard_Failure &) {
        return MCADStatusInvalidFile;
    } catch (...) {
        return MCADStatusInvalidFile;
    }
}
