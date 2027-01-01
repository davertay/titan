import Foundation

public struct SkillResource: Sendable, Hashable {
    public let name: String
    public let fileUrl: URL

    public var folderUrl: URL {
        fileUrl.deletingLastPathComponent()
    }

    public init(name: String, fileUrl: URL) {
        self.name = name
        self.fileUrl = fileUrl
    }

    /// The Skill whose `SKILL.md` is `fileUrl`, named after its folder, as the bundle lays them out.
    public init(fileUrl: URL) {
        self.init(name: fileUrl.deletingLastPathComponent().lastPathComponent, fileUrl: fileUrl)
    }
}

/// The folder every bundled Skill's folder sits in, so one extra directory reaches them all.
public let skillsFolder: URL = {
    guard let url = Bundle.module.url(forResource: "skills", withExtension: nil, subdirectory: "Resources") else {
        preconditionFailure("Missing the skills folder")
    }
    return url
}()

public func loadSkill(_ skill: Skill) -> SkillResource {
    let url = Bundle.module.url(
        forResource: "SKILL",
        withExtension: "md",
        subdirectory: "Resources/skills/\(skill.rawValue)"
    )
    guard let url else {
        preconditionFailure("Missing skill file '\(skill.rawValue)'")
    }
    return SkillResource(name: skill.rawValue, fileUrl: url)
}
