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

/// Shared environment detection for CPU, timing, memory, and VM-size tests.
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

    static var enforceStrictHostBudgets: Bool {
        !runningUnderSanitizer && (!isCI || explicitPerfTests)
    }

    static var budgetSkipReason: String {
        runningUnderSanitizer
            ? "\(sanitizerName) instrumentation adds 3-10x overhead / shadow memory"
            : "GITHUB_ACTIONS shared VM contention (set COVE_PERF_TESTS=1 to enforce)"
    }

    static func scaledBudget(_ localBudget: Double) -> Double {
        (isCI && !explicitPerfTests) ? localBudget * ciBudgetFactor : localBudget
    }
}

/// Parent of every suite. Several tests measure the whole process (CPU
/// budget, memory growth, VM size), so everything runs one test at a time,
/// the way XCTest ran it.
@Suite(.serialized) struct MonitorSuite {}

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
            fileID: "CoveModMonitorTests/\(name)", filePath: path,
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
