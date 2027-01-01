import Testing

@testable import IssueGraph

@Suite("IssueGraph.transitiveReduction")
struct TransitiveReductionTests {

    @Test("Reduces an empty graph to an empty graph")
    func reducesEmptyGraph() {
        #expect(IssueGraph.transitiveReduction([]).isEmpty)
    }

    @Test("Leaves a single node with no dependencies untouched")
    func leavesSingleNodeUntouched() {
        #expect(IssueGraph.transitiveReduction([node(1)]) == [node(1)])
    }

    @Test("Keeps every edge of a linear chain")
    func keepsLinearChain() {
        // 1 → 2 → 3 → 4: each edge is the only path between its endpoints.
        let nodes = (1 ... 4).map { node($0, deps: $0 == 1 ? [] : [$0 - 1]) }

        #expect(IssueGraph.transitiveReduction(nodes) == nodes)
    }

    @Test("Drops a shortcut edge that a two-hop chain already implies")
    func dropsShortcutOverTwoHopChain() {
        // 1 → 2 → 3 plus a direct 1 → 3: the chain already shows 1 reaching 3.
        let nodes = [node(1), node(2, deps: [1]), node(3, deps: [1, 2])]

        #expect(IssueGraph.transitiveReduction(nodes) == [node(1), node(2, deps: [1]), node(3, deps: [2])])
    }

    @Test("Keeps every edge of a diamond")
    func keepsDiamond() {
        // 1 → {2, 3} → 4: no edge is implied by another path, and there's no direct 1 → 4 to drop.
        let nodes = [node(1), node(2, deps: [1]), node(3, deps: [1]), node(4, deps: [2, 3])]

        #expect(IssueGraph.transitiveReduction(nodes) == nodes)
    }

    @Test("Drops a shortcut edge spanning several levels")
    func dropsMultiHopShortcut() {
        // 1 → 2 → 3 → 4 → 5 with a direct 1 → 5 spanning three intermediate nodes.
        let nodes = [
            node(1),
            node(2, deps: [1]),
            node(3, deps: [2]),
            node(4, deps: [3]),
            node(5, deps: [1, 4]),
        ]

        let reduced = IssueGraph.transitiveReduction(nodes)

        #expect(reduced.map(\.dependencies) == [[], [1], [2], [3], [4]])
    }

    @Test("Drops only the redundant edge when a node mixes redundant and load-bearing dependencies")
    func dropsOnlyTheRedundantEdge() {
        // 4 depends on 1 (redundant, reached via 2), 2 (direct), and 3 (an unrelated root).
        let nodes = [node(1), node(2, deps: [1]), node(3), node(4, deps: [1, 2, 3])]

        let reduced = IssueGraph.transitiveReduction(nodes)

        #expect(reduced.last?.dependencies == [2, 3])
    }

    @Test("Preserves each node's identity and order while trimming dependencies")
    func preservesNodeIdentityAndOrder() {
        // Built inline rather than via `node(_:deps:)`, which would give every node the same status:
        // three distinct ones make a rebuild that drops or defaults `status` fail.
        let nodes = [
            DAGNode(number: 1, title: "Issue 1", status: .done, dependencies: []),
            DAGNode(number: 2, title: "Issue 2", status: .inProgress, dependencies: [1]),
            DAGNode(number: 3, title: "Issue 3", status: .failed, dependencies: [1, 2]),
        ]

        let reduced = IssueGraph.transitiveReduction(nodes)

        #expect(reduced.map(\.dependencies) == [[], [1], [2]])
        #expect(reduced.map(\.number) == [1, 2, 3])
        #expect(reduced.map(\.title) == ["Issue 1", "Issue 2", "Issue 3"])
        #expect(reduced.map(\.status) == [.done, .inProgress, .failed])
    }
}
