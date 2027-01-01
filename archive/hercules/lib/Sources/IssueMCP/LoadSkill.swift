import Foundation
import Skills

// The seam below the MCP transport, driven directly by tests without real stdio.

/// What `load_skill` returns for the Skill whose `SKILL.md` is `skill` (ADR 0013): its name, the
/// absolute path of its folder — where the files and scripts it refers to live — and its full text, so
/// an agent can re-read the Skill whenever it has lost it, as after its context is compacted.
public func loadSkill(at skill: URL) throws -> String {
    let resource = SkillResource(fileUrl: skill)
    let text = try String(contentsOf: skill, encoding: .utf8)
    return """
        Skill: \(resource.name)
        Folder: \(resource.folderUrl.path)

        \(text)
        """
}
