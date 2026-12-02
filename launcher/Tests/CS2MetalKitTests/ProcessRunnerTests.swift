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
}
