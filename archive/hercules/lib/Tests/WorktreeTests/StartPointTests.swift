import Foundation
import Testing

@testable import Worktree

@Suite("Worktree start point")
struct StartPointTests {

    @Test("Local base already containing origin/<base> is cut from local, keeping unpushed commits")
    func localContainsOrigin() {
        let startPoint = worktreeStartPoint(base: "main", hasOriginBase: true, baseContainsOriginBase: true)
        #expect(startPoint == "main")
    }

    @Test("origin/<base> ahead of local base is cut from origin")
    func originAhead() {
        // Local is a strict ancestor of origin, so it doesn't contain origin.
        let startPoint = worktreeStartPoint(base: "main", hasOriginBase: true, baseContainsOriginBase: false)
        #expect(startPoint == "origin/main")
    }

    @Test("Diverged local and origin/<base> are cut from origin")
    func diverged() {
        // Neither contains the other; the remote is the source of truth for PRs.
        let startPoint = worktreeStartPoint(base: "develop", hasOriginBase: true, baseContainsOriginBase: false)
        #expect(startPoint == "origin/develop")
    }

    @Test("No origin, or no origin/HEAD, falls back to the local default branch")
    func noOrigin() {
        #expect(worktreeStartPoint(base: "main", hasOriginBase: false, baseContainsOriginBase: false) == "main")
        #expect(worktreeStartPoint(base: "trunk", hasOriginBase: false, baseContainsOriginBase: true) == "trunk")
    }
}
