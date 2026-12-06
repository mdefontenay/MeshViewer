import Foundation
import Testing

/// Speed tests time real work, so they run in their own pass with nothing else running beside
/// them (CLAUDE.md, Commands): `TEST_RUNNER_MESHKIT_SPEED=1 xcodebuild test … -parallel-testing-enabled NO`.
/// In the normal pass they're skipped, so the suite has no false failures from the load.
public enum SpeedPass {
    public static let isOn = ProcessInfo.processInfo.environment["MESHKIT_SPEED"] == "1"
    /// `TEST_RUNNER_MESH_MEASURE=1`: the STEP measurements mesh at every level too (~1 min more).
    public static let allLevels = ProcessInfo.processInfo.environment["MESH_MEASURE"] == "1"
}

extension Trait where Self == ConditionTrait {
    /// A test that times work: it runs only in the speed pass.
    public static var speed: Self {
        .enabled(if: SpeedPass.isOn, "Speed tests run in their own pass (TEST_RUNNER_MESHKIT_SPEED=1)")
    }

    /// A check too heavy for the normal pass (seconds of work, the user's biggest files): it
    /// runs in the speed pass, beside nothing else.
    public static var heavy: Self {
        .enabled(if: SpeedPass.isOn, "Heavy checks run in the speed pass (TEST_RUNNER_MESHKIT_SPEED=1)")
    }
}
