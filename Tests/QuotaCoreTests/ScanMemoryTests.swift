import XCTest
@testable import QuotaCore

/// Reading the logs must cost what a few chunks cost, however large the logs
/// are: gigabytes of them once took the whole Mac's memory (issue 18).
final class ScanMemoryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        CostEstimator.resetCache()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        CostEstimator.resetCache()
    }

    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    private final class Peak: @unchecked Sendable {
        private let lock = NSLock()
        private var running = true
        private var highest: UInt64 = 0
        private let done = DispatchSemaphore(value: 0)

        init() {
            Thread.detachNewThread { [self] in
                while true {
                    let now = ScanMemoryTests.footprint()
                    lock.lock()
                    highest = max(highest, now)
                    let go = running
                    lock.unlock()
                    if !go { break }
                    usleep(1_000)
                }
                done.signal()
            }
        }

        func stop() -> UInt64 {
            lock.lock(); running = false; lock.unlock()
            done.wait()
            return highest
        }
    }

    /// `QUOTABAR_SCAN_FILES` and `QUOTABAR_SCAN_MB` make it a larger tree.
    func testALargeLogIsReadInLittleMemory() throws {
        let environment = ProcessInfo.processInfo.environment
        let files = environment["QUOTABAR_SCAN_FILES"].flatMap(Int.init) ?? 1
        let megabytes = environment["QUOTABAR_SCAN_MB"].flatMap(Int.init) ?? 192
        let day = root.appendingPathComponent("codex/2026/12/01")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)

        // A megabyte as Codex writes it: long tool output, then one count.
        let filler = #"{"timestamp":"2026-12-01T10:00:00.000Z","type":"response_item","payload":{"output":""#
            + String(repeating: "x", count: 130_000) + "\"}}\n"
        let block = Data(String(repeating: filler, count: 8).utf8)
        var expected = 0
        for index in 0..<files {
            let url = day.appendingPathComponent("rollout-\(index).jsonl")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            for megabyte in 0..<megabytes {
                // Its own figure each time, or they count as one record.
                let input = index * megabytes + megabyte + 1
                expected += input
                try handle.write(contentsOf: block)
                try handle.write(contentsOf: Data((#"{"timestamp":"2026-12-01T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\#(input),"output_tokens":10}}}}"# + "\n").utf8))
            }
            try handle.close()
        }

        let nowhere = root.appendingPathComponent("none")
        let paths = CostPaths(
            claudeProjects: nowhere, codexSessions: root.appendingPathComponent("codex"),
            openCodeDatabase: nowhere, antigravityConversations: [])
        let before = Self.footprint()
        let peak = Peak()
        let scan = CostEstimator.archiveScan(paths: paths, since: .distantPast)
        let highest = peak.stop()
        let grown = Int(highest > before ? highest - before : 0) >> 20
        print("scan of \(files) × \(megabytes) MB grew by \(grown) MB")

        let input = scan.days.values.flatMap(\.values).flatMap(\.values).reduce(0) { $0 + $1.input }
        XCTAssertEqual(input, expected, "every count in the log")
        let workers = min(files, ProcessInfo.processInfo.activeProcessorCount)
        XCTAssertLessThan(grown, 48 + 16 * workers)
    }
}
