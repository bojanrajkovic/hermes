import Foundation
import GitHubKit
import Testing
@testable import ChecksUI
@testable import StateKit

func run(
    _ name: String, _ status: CheckRun.Status = .completed, _ conclusion: CheckRun.Conclusion? = .success,
    workflow: String? = "ci", id: Int = 0, started: Date? = nil, completed: Date? = nil, app: String? = "GitHub Actions"
) -> Check {
    .run(CheckRun(
        databaseID: id == 0 ? abs(name.hashValue) : id, name: name, status: status, conclusion: conclusion,
        startedAt: started, completedAt: completed, detailsURL: URL(string: "https://example.com/\(name)"),
        appName: app, workflow: workflow.map { .init(name: $0, runID: 1) }
    ))
}

@Suite struct CheckListTests {
    @Test func statesFromRunsAndStatuses() {
        #expect(run("a", .inProgress, nil).state == .running)
        #expect(run("a", .queued, nil).state == .queued)
        #expect(run("a", .waiting, nil).state == .queued)
        #expect(run("a", .completed, .timedOut).state == .failed)
        #expect(run("a", .completed, .cancelled).state == .cancelled)
        #expect(run("a", .completed, .actionRequired).state == .actionRequired)
        #expect(run("a", .completed, .skipped).state == .skipped)
        #expect(run("a", .completed, .neutral).state == .neutral)
        #expect(Check.status(.init(context: "c", state: .error, targetURL: nil, description: nil)).state == .failed)
        #expect(Check.status(.init(context: "c", state: .expected, targetURL: nil, description: nil)).state == .expected)
        // Every state has its own glyph shape.
        #expect(Set(CheckState.allCases.map(\.symbol)).count == CheckState.allCases.count)
    }

    @Test func failedOrCancelledActionsJobsCanRunAgain() {
        #expect(run("a", .completed, .failure).canRerun)
        #expect(run("a", .completed, .timedOut).canRerun)
        #expect(run("a", .completed, .cancelled).canRerun)
        #expect(!run("a").canRerun)
        #expect(!run("a", .inProgress, nil).canRerun)
        // Another app's check, and a legacy status, are not GitHub Actions jobs.
        #expect(!run("a", .completed, .failure, workflow: nil, app: "Vercel").canRerun)
        #expect(!Check.status(.init(context: "c", state: .failure, targetURL: nil, description: nil)).canRerun)
    }

    @Test func aCheckWithOnlyALinkHasNoPage() {
        #expect(run("a", .completed, .failure).mayHaveContent)
        #expect(run("a", .inProgress, nil).mayHaveContent)
        // GitHub has no log for a job that it skipped.
        #expect(!run("a", .completed, .skipped).mayHaveContent)
        // Another app's check may have a summary, whatever its conclusion.
        #expect(run("a", .completed, .skipped, workflow: nil, app: "Vercel").mayHaveContent)
        #expect(!Check.status(.init(context: "c", state: .success, targetURL: nil, description: "Deployed")).mayHaveContent)
    }

    @Test func anOpenCheckFollowsItsNextAttempt() {
        let failed = run("tests", .completed, .failure, id: 1)
        let other = run("build", id: 2)
        let refreshed = run("tests", id: 1)
        let rerun = run("tests", .queued, nil, id: 3)
        // A check with the same name in a different workflow, or from a different app, isn't a new attempt.
        let lookalikes = [run("tests", workflow: "pr", id: 4), run("tests", workflow: nil, id: 5, app: "Vercel")]

        #expect(CheckList.current(failed, in: [other, refreshed]) == refreshed)
        #expect(CheckList.current(failed, in: lookalikes + [other, rerun]) == rerun)
        // The job can be missing from the list for a moment while GitHub queues it again.
        #expect(CheckList.current(failed, in: lookalikes + [other]) == failed)
    }

    @Test func eachRunWithAFailedJobIsRunAgainOnce() {
        func job(_ name: String, _ conclusion: CheckRun.Conclusion, runID: Int) -> Check {
            .run(CheckRun(
                databaseID: abs(name.hashValue), name: name, status: .completed, conclusion: conclusion, startedAt: nil,
                completedAt: nil, detailsURL: nil, appName: "GitHub Actions", workflow: .init(name: "ci", runID: runID)
            ))
        }
        let checks = [job("a", .failure, runID: 2), job("b", .success, runID: 3), job("c", .cancelled, runID: 2), job("d", .failure, runID: 1)]
        #expect(CheckList.rerunnableRuns(checks) == [2, 1])
    }

    @Test func groupsByWorkflowWithTheRestLast() {
        let status = Check.status(.init(context: "ci/legacy", state: .success, targetURL: nil, description: nil))
        let groups = CheckList.grouped([
            run("build"), status, run("title", workflow: "pr"), run("vercel", workflow: nil, app: "Vercel"), run("lint"),
        ])
        #expect(groups.map(\.title) == ["ci", "pr", "Other checks"])
        #expect(groups.map { $0.checks.map(\.name) } == [["build", "lint"], ["title"], ["ci/legacy", "vercel"]])
    }

    @Test func requiredChecksThatNothingReportedComeFirst() throws {
        let loaded = CommitChecks(checks: [run("build"), run("lint", .completed, .failure)], isLoaded: true)
        let shown = loaded.shown(requiring: ["build", "title"])

        #expect(CheckList.grouped(shown).map(\.title) == ["Required, not reported", "ci"])
        #expect(CheckList.grouped(shown).map { $0.checks.map(\.name) } == [["title"], ["build", "lint"]])
        #expect(CheckList.attentionFirst(shown).map(\.name) == ["lint", "title", "build"])
        #expect(CheckList.rollup(shown) == "1 passed, 1 failed, 1 not reported")
        // Hermes can't tell which checks are missing until the first load.
        #expect(CommitChecks().shown(requiring: ["build"]).isEmpty)
    }

    @Test func rollupAndAttentionOrder() {
        let checks = [
            run("a"), run("b", .inProgress, nil), run("c", .completed, .failure), run("d"),
            run("e", .completed, .skipped), run("f", .completed, .failure),
        ]
        #expect(CheckList.rollup(checks) == "2 passed, 2 failed, 1 running, 1 skipped")
        #expect(CheckList.rollup([]) == "No checks")
        #expect(CheckList.attentionFirst(checks).map(\.name) == ["c", "f", "b", "a", "d", "e"])
        #expect(CheckList.defaultSelection(checks) == checks[2].id)
        #expect(CheckList.defaultSelection([checks[0], checks[1]]) == checks[0].id)
    }

    @Test func durations() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(CheckList.duration(from: start, to: start.addingTimeInterval(130)) == "2m 10s")
        #expect(CheckList.duration(from: start, to: start.addingTimeInterval(34)) == "34s")
        #expect(CheckList.duration(from: start, to: start.addingTimeInterval(0.2)) == "0s")
    }

    @Test func jobStepsDecode() throws {
        let json = """
            {"status": "in_progress", "steps": [
              {"name": "Set up job", "status": "completed", "conclusion": "success", "number": 1,
               "started_at": "2026-11-11T02:46:28Z", "completed_at": "2026-11-11T02:46:29Z"},
              {"name": "Run tests", "status": "in_progress", "conclusion": null, "number": 2,
               "started_at": "2026-11-11T02:46:29Z", "completed_at": null},
              {"name": "Post", "status": "pending", "conclusion": null, "number": 3, "started_at": null, "completed_at": null}
            ]}
            """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let job = try decoder.decode(ActionsJob.self, from: Data(json.utf8))
        #expect(!job.isCompleted)
        #expect(job.steps?.map(\.state) == [.passed, .running, .queued])
    }
}
