import AppKit
import MeshHDF5
import SwiftUI

/// The standard About panel, with the version as "3.0 beta N" while `MVBetaNumber` is in the
/// Info.plist (DESIGN.md §8), and credits for the libraries the app ships (OpenCASCADE: LGPL; HDF5: BSD-style).
struct AboutCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About \(QuitCommands.appName)") {
                NSApp.orderFrontStandardAboutPanel(options: [
                    .applicationVersion: AboutPanel.version,
                    .credits: AboutPanel.credits,
                ])
            }
        }
    }
}

enum AboutPanel {
    /// "3.0 beta 1" during the beta, "3.0" for the release. The build number follows in parentheses.
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        guard let beta = info["MVBetaNumber"] as? Int else { return version }
        return String(localized: "\(version) beta \(beta)")
    }

    static var credits: NSAttributedString {
        let framework = Bundle(identifier: "com.mdefontenay.MeshViewer.OpenCASCADE")
        let version = framework?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ]
        let text = NSMutableAttributedString(
            string: String(localized: "Uses Open CASCADE Technology \(version), © Open Cascade SAS, under the GNU Lesser General Public License version 2.1 with the Open CASCADE exception.\n"),
            attributes: base)
        func link(_ title: String, _ url: URL?) {
            guard let url else { return }
            var attributes = base
            attributes[.link] = url
            text.append(NSAttributedString(string: title, attributes: attributes))
        }
        link(String(localized: "License"), framework?.url(forResource: "LICENSE_LGPL_21", withExtension: "txt"))
        text.append(NSAttributedString(string: " · ", attributes: base))
        link(String(localized: "Exception"), framework?.url(forResource: "OCCT_LGPL_EXCEPTION", withExtension: "txt"))
        text.append(NSAttributedString(string: " · ", attributes: base))
        link(String(localized: "Source Code"), URL(string: "https://github.com/Open-Cascade-SAS/OCCT"))

        text.append(NSAttributedString(
            string: String(localized: "\n\nUses HDF5 \(HDF5Library.version), © The HDF Group.\n"),
            attributes: base))
        link(String(localized: "License"), HDF5Library.licenseURL)
        return text
    }
}
