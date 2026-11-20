import Foundation

/// The tasks of an Obsidian vault: one Markdown note per task in its tasks folder, `t-042.md`,
/// whose YAML frontmatter is the source of truth (`id`, `title`, `status`, `priority`, `due`,
/// `sensitive`...). Lineup reads the open ones and edits a note's frontmatter in place, line
/// by line, so the body and the keys it does not know stay as they were.
public struct TaskVault: Sendable {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public init(config: Config) {
        self.init(folder: config.tasksFolderURL)
    }

    /// The statuses of a task still to do.
    public static let openStatuses: Set<String> = ["todo", "doing", "waiting"]
    /// The project part of a task key, `T` in `T-042`.
    public static let keyPrefix = "T"

    /// The open tasks, in file order; the backlog sorts them by priority.
    public func openTasks() throws -> [Ticket] {
        try taskFiles().compactMap { url in
            guard let task = Self.parse(try String(contentsOf: url, encoding: .utf8), file: url),
                  Self.openStatuses.contains(task.status) else { return nil }
            return task
        }
    }

    /// The latest change to the folder or to one of its notes, to reload only when it moved.
    public func modifiedAt() -> Date? {
        let manager = FileManager.default
        let dates = ([folder] + ((try? taskFiles()) ?? [])).compactMap { url in
            (try? manager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        return dates.max()
    }

    /// Closes the task: `status: done` and `done_at` today.
    public func close(key: String, today: String = String(localMinute(Date()).prefix(10))) throws {
        try edit(key: key, ["status": "done", "done_at": today])
    }

    /// Sets the priority, written in lower case as the vault keeps it.
    public func setPriority(key: String, priority: String) throws {
        try edit(key: key, ["priority": priority.lowercased()])
    }

    /// Creates a task with the next free id and every key of the vault's format, and answers
    /// its key.
    public func create(title: String, today: String = String(localMinute(Date()).prefix(10))) throws -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw ShellError("a task needs a title") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let number = try taskFiles().compactMap { Self.number(of: $0) }.max().map { $0 + 1 } ?? 1
        let key = "\(Self.keyPrefix)-\(String(format: "%03d", number))"
        let note = """
        ---
        id: \(key)
        title: \(Self.quoted(title))
        status: todo
        priority: medium
        created: \(today)
        due:
        done_at:
        requester: ""
        source: ""
        note: ""
        origin: manual
        jira: ""
        sensitive: false
        ---

        Créée depuis Lineup le \(today).

        """
        let url = fileURL(for: key)
        // Never overwrite: an id is never reused.
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ShellError("\(key) already exists") }
        try note.write(to: url, atomically: true, encoding: .utf8)
        return key
    }

    /// The note of a key, `T-042` in `t-042.md`.
    public func fileURL(for key: String) -> URL {
        folder.appendingPathComponent("\(key.lowercased()).md")
    }

    // MARK: Reading

    func taskFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { Self.number(of: $0) != nil }
            .sorted { (Self.number(of: $0) ?? 0) < (Self.number(of: $1) ?? 0) }
    }

    /// The number of a task file, 42 for `t-042.md`, or nil for any other file.
    static func number(of url: URL) -> Int? {
        guard url.pathExtension == "md" else { return nil }
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        guard name.hasPrefix("\(keyPrefix.lowercased())-") else { return nil }
        return Int(name.dropFirst(keyPrefix.count + 1))
    }

    /// The task a note describes, or nil when it has no frontmatter.
    static func parse(_ text: String, file: URL) -> Ticket? {
        guard let fields = frontmatter(of: text) else { return nil }
        let key = fields["id"].flatMap { $0.isEmpty ? nil : $0.uppercased() }
            ?? file.deletingPathExtension().lastPathComponent.uppercased()
        let priority = fields["priority"].flatMap { $0.isEmpty ? nil : $0.prefix(1).uppercased() + $0.dropFirst().lowercased() } ?? "Medium"
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        day.locale = Locale(identifier: "en_US_POSIX")
        return Ticket(
            key: key,
            summary: fields["title"] ?? "",
            priority: priority,
            status: fields["status"]?.lowercased() ?? "todo",
            created: fields["created"].flatMap { day.date(from: $0) },
            due: fields["due"].flatMap { $0.isEmpty ? nil : $0 },
            sensitive: fields["sensitive"]?.lowercased() == "true"
        )
    }

    /// The flat `key: value` pairs of the frontmatter, values unquoted, or nil without one.
    static func frontmatter(of text: String) -> [String: String]? {
        let lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return nil }
        var fields: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("#") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            fields[key] = unquoted(stripComment(String(line[line.index(after: colon)...])))
        }
        return fields
    }

    /// The value without a trailing `# comment`, outside quotes.
    static func stripComment(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard !value.hasPrefix("\""), !value.hasPrefix("'"), let hash = value.range(of: " #") else { return value }
        return String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces)
    }

    static func unquoted(_ value: String) -> String {
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            var result = "", escaping = false
            for character in value.dropFirst().dropLast() {
                if escaping {
                    result.append(character == "n" ? "\n" : character)
                    escaping = false
                } else if character == "\\" {
                    escaping = true
                } else {
                    result.append(character)
                }
            }
            return result
        }
        if value.count >= 2, value.hasPrefix("'"), value.hasSuffix("'") {
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return value
    }

    static func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: Writing

    /// Replaces the given keys' lines of the task's frontmatter, adding the missing ones before
    /// its closing line; the rest of the note is written back untouched.
    func edit(key: String, _ values: [String: String]) throws {
        let url = fileURL(for: key)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ShellError("\(key) : tâche introuvable dans \(folder.path)") }
        var lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              var end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
            throw ShellError("\(key) : pas de frontmatter")
        }
        for (name, value) in values.sorted(by: { $0.key < $1.key }) {
            let line = "\(name): \(value)"
            if let index = lines[1..<end].firstIndex(where: { $0.hasPrefix("\(name):") }) {
                lines[index] = line
            } else {
                lines.insert(line, at: end)
                end += 1
            }
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
