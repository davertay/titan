import Agent
import Clocks
import Dependencies
import Foundation
import Testing

@testable import Chat
@testable import Design
@testable import WorkflowContainer

/// What closing a Workflow window does to the agents behind it: they are stopped, as by the toolbar's
/// Stop, and the Workflow's agent processes are closed — a Chat keeps its process between Turns, and with
/// the window gone nobody is left to send it one.
@MainActor
@Suite("Closing a Workflow window")
struct WorkflowWindowCloseTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test(.timeLimit(.minutes(1)))
    func closingTheWindowStopsItsTurnsAndClosesTheWorkflowsProcesses() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkflowWindowCloseTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let closed = LockIsolated<[UUID]>([])

        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.continuousClock = ImmediateClock()
            $0.agentClient.start = { @Sendable _ in
                // Runs until it is stopped.
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
            $0.agentClient.closeWorkflow = { @Sendable workflowID in
                closed.withValue { $0.append(workflowID) }
            }
        } operation: {
            let id = UUID(0)
            let directory = root.appending(component: id.uuidString)
            try FileManager.default.createDirectory(at: workflowWorktree(in: directory), withIntermediateDirectories: true)
            let workflow = WorkflowContainerModel(data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo"))
            let engine = try #require(workflow.designModel).engine

            engine.draftText = "design the sync"
            engine.submit()
            await Self.waitUntil { engine.hasTurnInFlight }

            workflow.closeWindow()

            #expect(workflow.isIdle)
            await Self.waitUntil { closed.value == [id] }
            #expect(closed.value == [id])
            await engine.runTask?.value
            #expect(!workflow.hasWorkInFlight)
        }
    }

    /// Polls `condition`, yielding between checks so the MainActor tasks can make progress.
    private static func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<10_000 {
            if condition() { return }
            await Task.yield()
        }
    }
}
