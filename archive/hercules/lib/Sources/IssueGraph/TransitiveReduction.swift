extension IssueGraph {

    /// Removes dependency edges that are already implied by a longer path between the same two nodes, so
    /// `DAGGraphView` doesn't draw a redundant shortcut arrow on top of a chain that already shows it. An
    /// edge u→v is dropped when some other path of length ≥2 already connects u to v — equivalently, when
    /// another of v's dependencies already depends on u transitively.
    ///
    /// Purely a rendering filter: the returned nodes are the input nodes with trimmed `dependencies`,
    /// leaving the persisted dependency data untouched.
    ///
    /// Precondition: a validated DAG (acyclic, all dependencies declared) — same precondition as
    /// `layeredLayout`; behaviour on a malformed graph is unspecified.
    public static func transitiveReduction(_ nodes: [DAGNode]) -> [DAGNode] {
        let closure = transitiveDependencies(nodes)

        return nodes.map { node in
            let impliedBySibling = Set(node.dependencies.flatMap { closure[$0, default: []] })
            return DAGNode(
                number: node.number,
                title: node.title,
                status: node.status,
                dependencies: node.dependencies.filter { !impliedBySibling.contains($0) }
            )
        }
    }

    /// Every node each node depends on, directly or transitively, via memoised DFS. Assumed acyclic, so
    /// the recursion terminates without an explicit visited set.
    private static func transitiveDependencies(_ nodes: [DAGNode]) -> [Int: Set<Int>] {
        let byNumber: [Int: DAGNode] = Dictionary(uniqueKeysWithValues: nodes.map { ($0.number, $0) })
        var closure: [Int: Set<Int>] = [:]

        func dependencies(of number: Int) -> Set<Int> {
            if let cached = closure[number] { return cached }
            var reachable: Set<Int> = []
            for dep in byNumber[number]?.dependencies ?? [] {
                reachable.insert(dep)
                reachable.formUnion(dependencies(of: dep))
            }
            closure[number] = reachable
            return reachable
        }

        for node in nodes {
            _ = dependencies(of: node.number)
        }
        return closure
    }
}
