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

    @Test func aFinishedRunReportsItsStatus() async throws {
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "echo one; exit 3"])
        #expect(result.status == 3)
        #expect(result.output.contains("one"))
    }
}
