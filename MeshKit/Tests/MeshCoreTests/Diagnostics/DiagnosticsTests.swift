import Testing
@testable import MeshCore

struct DiagnosticsTests {
    @Test func subsystemMatchesApp() {
        #expect(Diagnostics.subsystem == "MeshViewer")
    }
}
