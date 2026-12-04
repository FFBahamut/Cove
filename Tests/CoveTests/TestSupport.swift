import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// The Command Line Tools ship Swift Testing but not XCTest, so the suites run
// on Swift Testing. The XCTAssert-style helpers below keep the test bodies
// readable and report failures as issues at the caller's line.

/// Shared environment detection for timing, CPU, memory-growth, and VM tests.
enum TestEnvironment {
    static var runningUnderThreadSanitizer: Bool {
        guard let handle = dlopen(nil, RTLD_NOW) else { return false }
        return dlsym(handle, "__tsan_init") != nil
    }

    static var runningUnderAddressSanitizer: Bool {
        guard let handle = dlopen(nil, RTLD_NOW) else { return false }
        return dlsym(handle, "__asan_init") != nil
    }

    static var runningUnderSanitizer: Bool {
        runningUnderThreadSanitizer || runningUnderAddressSanitizer
    }

    static var sanitizerName: String {
        if runningUnderThreadSanitizer && runningUnderAddressSanitizer { return "TSan+ASan" }
        if runningUnderThreadSanitizer { return "ThreadSanitizer" }
        if runningUnderAddressSanitizer { return "AddressSanitizer" }
        return "sanitizer"
    }

    static var isCI: Bool {
        ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil
    }

    static var explicitPerfTests: Bool {
        ProcessInfo.processInfo.environment["COVE_PERF_TESTS"] == "1"
    }

    /// Documented 8x multiplier for CPU and wall-clock budgets on shared
    /// virtualized GitHub Actions runners (`macos-15` / `macos-15-intel`,
    /// where `--enable-code-coverage` and VM preemption slow tight loops).
    static let ciBudgetFactor: Double = 8.0

    /// Strict host-dependent budgets (CPU%, memory growth, VM size, thread
    /// scheduling rates) are enforced locally and whenever `COVE_PERF_TESTS=1`
    /// is set, and relaxed/skipped under sanitizers or unflagged CI VMs.
    static var enforceStrictHostBudgets: Bool {
        !runningUnderSanitizer && (!isCI || explicitPerfTests)
    }

    static var budgetSkipReason: String {
        runningUnderSanitizer
            ? "\(sanitizerName) instrumentation adds 3-10x overhead"
            : "GITHUB_ACTIONS shared VM contention (set COVE_PERF_TESTS=1 to enforce)"
    }

    static func scaledBudget(_ localBudget: Double) -> Double {
        (isCI && !explicitPerfTests) ? localBudget * ciBudgetFactor : localBudget
    }
}

/// Parent of every suite. Several tests measure the whole process (CPU
/// budget, memory growth, VM size), so everything runs one test at a time,
/// the way XCTest ran it.
@Suite(.serialized) struct CoveSuite {}

struct UnwrapFailure: Error, CustomStringConvertible {
    let description: String
}

/// Lets the helpers' own tests catch failures instead of recording them.
final class FailureLog: @unchecked Sendable {
    @TaskLocal static var current: FailureLog?

    private let lock = NSLock()
    private var lines: [String] = []

    var messages: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }
}

private func fail(_ what: String, _ message: String, _ file: StaticString, _ line: UInt) {
    let path = "\(file)"
    let name = path.split(separator: "/").last.map(String.init) ?? path
    let text = message.isEmpty ? what : "\(what) - \(message)"
    if let log = FailureLog.current {
        log.append(text)
        return
    }
    Issue.record(
        Comment(rawValue: text),
        sourceLocation: SourceLocation(
            fileID: "CoveTests/\(name)", filePath: path,
            line: Int(line), column: 1))
}

/// Evaluates an autoclosure, recording a thrown error as a failure.
private func evaluate<T>(_ body: () throws -> T, _ message: String, _ file: StaticString, _ line: UInt) -> T? {
    do {
        return try body()
    } catch {
        fail("threw \(error)", message, file, line)
        return nil
    }
}

func XCTAssertEqual<T: Equatable>(
    _ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let x = evaluate(a, message(), file, line), let y = evaluate(b, message(), file, line) else { return }
    if x != y { fail("(\(x)) is not equal to (\(y))", message(), file, line) }
}

func XCTAssertEqual<T: Numeric & Comparable>(
    _ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T,
    accuracy: T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let x = evaluate(a, message(), file, line), let y = evaluate(b, message(), file, line) else { return }
    // Larger minus smaller, so unsigned types can't underflow. NaN fails the check.
    let difference = x > y ? x - y : y - x
    if !(difference <= accuracy) {
        fail("(\(x)) is not equal to (\(y)) +/- (\(accuracy))", message(), file, line)
    }
}

func XCTAssertNotEqual<T: Equatable>(
    _ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let x = evaluate(a, message(), file, line), let y = evaluate(b, message(), file, line) else { return }
    if x == y { fail("(\(x)) is equal to (\(y))", message(), file, line) }
}

func XCTAssertTrue(
    _ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let value = evaluate(condition, message(), file, line) else { return }
    if !value { fail("is not true", message(), file, line) }
}

func XCTAssert(
    _ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertTrue(try condition(), message(), file: file, line: line)
}

func XCTAssertFalse(
    _ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let value = evaluate(condition, message(), file, line) else { return }
    if value { fail("is not false", message(), file, line) }
}

func XCTAssertNil(
    _ value: @autoclosure () throws -> Any?, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let result = evaluate(value, message(), file, line) else { return }
    if let some = result { fail("(\(some)) is not nil", message(), file, line) }
}

func XCTAssertNotNil(
    _ value: @autoclosure () throws -> Any?, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let result = evaluate(value, message(), file, line) else { return }
    if result == nil { fail("is nil", message(), file, line) }
}

func XCTAssertGreaterThan<T: Comparable>(
    _ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let x = evaluate(a, message(), file, line), let y = evaluate(b, message(), file, line) else { return }
    if !(x > y) { fail("(\(x)) is not greater than (\(y))", message(), file, line) }
}

func XCTAssertGreaterThanOrEqual<T: Comparable>(
    _ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let x = evaluate(a, message(), file, line), let y = evaluate(b, message(), file, line) else { return }
    if !(x >= y) { fail("(\(x)) is less than (\(y))", message(), file, line) }
}

func XCTAssertLessThan<T: Comparable>(
    _ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let x = evaluate(a, message(), file, line), let y = evaluate(b, message(), file, line) else { return }
    if !(x < y) { fail("(\(x)) is not less than (\(y))", message(), file, line) }
}

func XCTAssertLessThanOrEqual<T: Comparable>(
    _ a: @autoclosure () throws -> T, _ b: @autoclosure () throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    guard let x = evaluate(a, message(), file, line), let y = evaluate(b, message(), file, line) else { return }
    if !(x <= y) { fail("(\(x)) is greater than (\(y))", message(), file, line) }
}

func XCTFail(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    fail("failed", message, file, line)
}

func XCTAssertThrowsError<T>(
    _ expression: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line,
    _ errorHandler: (_ error: any Error) -> Void = { _ in }
) {
    do {
        _ = try expression()
        fail("did not throw an error", message(), file, line)
    } catch {
        errorHandler(error)
    }
}

func XCTUnwrap<T>(
    _ value: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) throws -> T {
    if let result = try value() { return result }
    fail("expected non-nil value of type \(T.self)", message(), file, line)
    throw UnwrapFailure(description: "unexpected nil \(T.self)")
}

extension CoveSuite {
    /// Each helper has to report a failure when its check doesn't hold, and
    /// stay quiet when it does.
    struct TestSupportTests {
        private static func failures(_ body: () throws -> Void) -> [String] {
            let log = FailureLog()
            FailureLog.$current.withValue(log) { try? body() }
            return log.messages
        }

        private static var failingChecks: [(String, () throws -> Void)] {
            [
                ("Equal", { XCTAssertEqual(1, 2) }),
                ("Equal accuracy", { XCTAssertEqual(1.0, 1.5, accuracy: 0.1) }),
                ("Equal accuracy Int", { XCTAssertEqual(10, 20, accuracy: 5) }),
                ("Equal accuracy NaN", { XCTAssertEqual(Double.nan, 0, accuracy: 1) }),
                ("NotEqual", { XCTAssertNotEqual("a", "a") }),
                ("True", { XCTAssertTrue(false) }),
                ("Assert", { XCTAssert(false) }),
                ("False", { XCTAssertFalse(true) }),
                ("Nil", { XCTAssertNil(Optional(3)) }),
                ("NotNil", { XCTAssertNotNil(Optional<Int>.none) }),
                ("GreaterThan", { XCTAssertGreaterThan(1, 2) }),
                ("GreaterThanOrEqual", { XCTAssertGreaterThanOrEqual(1, 2) }),
                ("LessThan", { XCTAssertLessThan(2, 1) }),
                ("LessThanOrEqual", { XCTAssertLessThanOrEqual(2, 1) }),
                ("Fail", { XCTFail("on purpose") }),
                ("ThrowsError", { XCTAssertThrowsError(0) }),
                ("Unwrap", { _ = try XCTUnwrap(Optional<Int>.none) }),
                ("thrown error", { XCTAssertEqual(try throwing(), 1) }),
            ]
        }

        @Test func testEveryHelperReportsFailures() {
            for (name, check) in Self.failingChecks {
                XCTAssertEqual(Self.failures(check).count, 1, name)
            }
            XCTAssertEqual(Self.failures { XCTFail("on purpose") }, ["failed - on purpose"])
        }

        @Test func testHelpersStayQuietWhenChecksHold() {
            var handled = false
            let found = Self.failures {
                XCTAssertEqual(UInt8(3), 5, accuracy: 2)
                XCTAssertEqual(0.1 + 0.2, 0.3, accuracy: 1e-9)
                XCTAssertNil(Optional<Int>.none)
                XCTAssertNotNil(Optional(1))
                XCTAssertEqual(try XCTUnwrap(Optional(7)), 7)
                XCTAssertGreaterThanOrEqual(2, 2)
                XCTAssertLessThanOrEqual(2, 2)
                XCTAssertThrowsError(try throwing()) { _ in handled = true }
            }
            XCTAssertEqual(found, [])
            XCTAssertTrue(handled)
        }
    }
}

private struct Boom: Error {}
private func throwing() throws -> Int { throw Boom() }
