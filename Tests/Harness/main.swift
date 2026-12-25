import Foundation

// Standalone harness for the app's pure decision logic (Shared/Logic/*.swift).
// The project has no unit-test target; run with Tests/run_harness.sh.

runProfileBindTests()
runSimPolicyTests()
runContentDeltaTests()
runProfileSyncTests()
runFinalPassTests()
runEnvironmentTests()
runStorageNamespaceTests()
runAMCClockTests()
runAMCTelemetryTests()
runAMCInsightsTests()
runAMCInsightsRecencyTests()
runAMCInsightsFoldTests()
runAMCSpecialtiesTests()
finishHarness()
