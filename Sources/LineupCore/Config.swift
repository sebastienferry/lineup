import Foundation

/// Settings, read from `~/.config/lineup/config.json`. Every key is optional: a missing one
/// takes its default, so the file only holds what differs.
public struct Config: Codable, Equatable, Sendable {
    /// The Obsidian vault the tasks live in; a leading "~" is the home directory.
    public var vaultPath: String
    /// The folder of the vault holding one note per task, `t-042.md`.
    public var tasksFolder: String
    /// Days the agenda shows, today included.
    public var agendaDays: Int
    public var refreshMinutes: Int
    /// Working hours the planner fits tasks into, "HH:MM", Monday to Friday.
    public var workdayStart: String
    public var workdayEnd: String
    /// Days ahead the planner may use, today included.
    public var planDays: Int
    /// The most tasks one "plan everything" run takes, highest priority first.
    public var maxPlanned: Int
    /// The model the planner asks, as `claude --model` takes it.
    public var planModel: String
    /// The `claude` command line; a leading "~" is the home directory.
    public var claudePath: String

    public static let defaults = Config(
        vaultPath: "~/Documents/Vaults/brain",
        tasksFolder: "tasks",
        agendaDays: 3,
        refreshMinutes: 5,
        workdayStart: "09:00",
        workdayEnd: "18:30",
        planDays: 5,
        maxPlanned: 8,
        planModel: "sonnet",
        claudePath: "~/.local/bin/claude"
    )

    public init(
        vaultPath: String, tasksFolder: String, agendaDays: Int, refreshMinutes: Int,
        workdayStart: String, workdayEnd: String, planDays: Int, maxPlanned: Int, planModel: String, claudePath: String
    ) {
        self.vaultPath = vaultPath
        self.tasksFolder = tasksFolder
        self.agendaDays = agendaDays
        self.refreshMinutes = refreshMinutes
        self.workdayStart = workdayStart
        self.workdayEnd = workdayEnd
        self.planDays = planDays
        self.maxPlanned = maxPlanned
        self.planModel = planModel
        self.claudePath = claudePath
    }

    /// Keys of earlier versions, such as the Jira ones, are ignored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config.defaults
        vaultPath = try c.decodeIfPresent(String.self, forKey: .vaultPath) ?? d.vaultPath
        tasksFolder = try c.decodeIfPresent(String.self, forKey: .tasksFolder) ?? d.tasksFolder
        agendaDays = try c.decodeIfPresent(Int.self, forKey: .agendaDays) ?? d.agendaDays
        refreshMinutes = try c.decodeIfPresent(Int.self, forKey: .refreshMinutes) ?? d.refreshMinutes
        workdayStart = try c.decodeIfPresent(String.self, forKey: .workdayStart) ?? d.workdayStart
        workdayEnd = try c.decodeIfPresent(String.self, forKey: .workdayEnd) ?? d.workdayEnd
        planDays = try c.decodeIfPresent(Int.self, forKey: .planDays) ?? d.planDays
        maxPlanned = try c.decodeIfPresent(Int.self, forKey: .maxPlanned) ?? d.maxPlanned
        planModel = try c.decodeIfPresent(String.self, forKey: .planModel) ?? d.planModel
        claudePath = try c.decodeIfPresent(String.self, forKey: .claudePath) ?? d.claudePath
    }

    /// `vaultPath` with a leading "~" expanded.
    public var vaultURL: URL { URL(fileURLWithPath: (vaultPath as NSString).expandingTildeInPath, isDirectory: true) }
    public var tasksFolderURL: URL { vaultURL.appendingPathComponent(tasksFolder, isDirectory: true) }

    /// `claudePath` with a leading "~" expanded.
    public var resolvedClaudePath: String { (claudePath as NSString).expandingTildeInPath }

    public static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/lineup/config.json")
    }

    /// The saved settings, or the defaults written to disk on first run so they can be edited.
    public static func load(from url: URL = fileURL) -> Config {
        if url == fileURL { migrateLegacyFolder() }
        if let data = try? Data(contentsOf: url), let config = try? JSONDecoder().decode(Config.self, from: data) {
            return config
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(defaults).write(to: url)
        }
        return defaults
    }

    /// Lineup was called BacklogBar: its settings and pins move to the new folder on first run.
    static func migrateLegacyFolder() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let legacy = home.appendingPathComponent(".config/backlogbar")
        let current = home.appendingPathComponent(".config/lineup")
        let manager = FileManager.default
        guard manager.fileExists(atPath: legacy.path), !manager.fileExists(atPath: current.path) else { return }
        try? manager.moveItem(at: legacy, to: current)
    }

    /// The task's note in Obsidian: `obsidian://open?vault=brain&file=tasks/t-042`.
    public func obsidianURL(for key: String) -> URL? {
        var components = URLComponents()
        components.scheme = "obsidian"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "vault", value: vaultURL.lastPathComponent),
            URLQueryItem(name: "file", value: "\(tasksFolder)/\(key.lowercased())"),
        ]
        return components.url
    }
}
