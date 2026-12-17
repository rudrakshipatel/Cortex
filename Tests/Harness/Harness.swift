import Foundation

// Minimal assert helpers for the standalone logic harness (no XCTest target).

var harnessFailures = 0
var harnessChecks = 0
var harnessSuite = ""

func suite(_ name: String, _ body: () -> Void) {
    harnessSuite = name
    print("▸ \(name)")
    body()
}

func check(_ cond: @autoclosure () -> Bool, _ msg: String, file: String = #fileID, line: Int = #line) {
    harnessChecks += 1
    if !cond() {
        harnessFailures += 1
        print("  ✗ [\(harnessSuite)] \(msg)  (\(file):\(line))")
    }
}

func checkEqual<T: Equatable>(_ a: T, _ b: T, _ msg: String, file: String = #fileID, line: Int = #line) {
    harnessChecks += 1
    if a != b {
        harnessFailures += 1
        print("  ✗ [\(harnessSuite)] \(msg): got \(a), expected \(b)  (\(file):\(line))")
    }
}

func finishHarness() -> Never {
    if harnessFailures == 0 {
        print("✓ all \(harnessChecks) checks passed")
        exit(0)
    }
    print("✗ \(harnessFailures) of \(harnessChecks) checks FAILED")
    exit(1)
}
