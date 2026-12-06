import Foundation
import Testing
@testable import MeshCore

/// Import Points… and Export Points… (DESIGN.md §8.13): any file of number pairs (commas,
/// semicolons, tabs, spaces, decimal commas, headers and comments), and an export read back the same.
struct PlotCSVTests {
    @Test(arguments: [
        "x,y\n0,1\n0.5,2.5\n1,-3e-2\n",
        "# experiment\nTime [s];p [Pa]\n0;1\n0,5;2,5\n1;-0,03\n",
        "t\tp\n0\t1\n0.5\t2.5\n1\t-0.03\n",
        "  0   1  \n0.5 2.5 9\n// note\n1 -0.03\n",
        "\"Time (s)\",\"Cp\"\n\"0\",\"1\"\n\"0.5\",\"2.5\"\n\"1\",\"-0.03\"\r\n",
    ])
    func readsNumberPairs(_ text: String) throws {
        let points = try PlotCSV.points(text)
        #expect(points.map(\.x) == [0, 0.5, 1])
        #expect(points.map(\.y) == [1, 2.5, -0.03])
    }

    @Test func noPairsIsAnError() {
        #expect(throws: PlotCSV.Failure.noPoints) { try PlotCSV.points("x,y\nhello,world\n") }
        #expect(PlotCSV.Failure.noPoints.errorDescription?.hasSuffix(".") == true)
    }

    @Test func exportReadsBack() throws {
        let points = (0..<50).map { SIMD2(Double($0) * 0.001, sin(Double($0)) * 1e5) }
        let text = PlotCSV.text(points + [SIMD2(.nan, 1)], xTitle: "Time", xUnit: "ms", yTitle: "Pressure \"p\"", yUnit: "kPa")
        #expect(text.hasPrefix("\"Time [ms]\",\"Pressure \"\"p\"\" [kPa]\"\n"))
        #expect(try PlotCSV.points(text) == points) // full precision, NaN left out
        #expect(PlotCSV.text([], xTitle: "Step", xUnit: nil, yTitle: "Cp", yUnit: nil) == "\"Step\",\"Cp\"\n")
    }
}
