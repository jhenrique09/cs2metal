@testable import CS2MetalKit
import Foundation
import Testing

struct ProcessRunnerTests {
    @Test func aStoppedRunIsACancellationNotAFailure() async throws {
        let run = Task {
            try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sleep"), ["30"], grace: 1)
        }
        try await Task.sleep(for: .milliseconds(300))
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
    }

    @Test func anAlreadyCancelledRunDoesNotStartTheProgram() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        let run = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/touch"), [marker.path])
        }
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func aFinishedRunReportsItsStatus() async throws {
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "echo one; exit 3"])
        #expect(result.status == 3)
        #expect(result.output.contains("one"))
    }

    @Test func theEndWaitsForOutputReadButNotYetFed() throws {
        let collector = LineCollector(keep: 1000, line: nil)
        let started = DispatchSemaphore(value: 0)
        let reader = Thread {
            _ = collector.take {
                started.signal()
                Thread.sleep(forTimeInterval: 0.2)
                return Data("no device\n".utf8)
            }
        }
        reader.start()
        started.wait()
        collector.finish { Data() }
        #expect(collector.text == "no device\n")
    }

    @Test func aLastLineWithoutItsEndIsKept() {
        let collector = LineCollector(keep: 1000, line: nil)
        #expect(collector.take { Data("one\ntw".utf8) })
        #expect(!collector.take { Data() })
        collector.finish { Data("o".utf8) }
        #expect(collector.text == "one\ntwo\n")
    }
}
