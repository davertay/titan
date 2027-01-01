import Agent
import Design
import Dependencies
import Foundation
import PullRequests

/// Registers app-wide dependencies. Call once at launch, before any window is shown.
public func bootstrapHercules() {
    prepareDependencies {
        // Agents' `gh` acts as the account Hercules opens pull requests as.
        $0.agentEnvironmentClient = .gitHub
    }
}
