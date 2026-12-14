import AppKit
import LineupCore
import Foundation

/// The app's state: what it read last, and every action, each followed by a refresh.
@MainActor
final class Store: ObservableObject {
    enum View: String, CaseIterable { case list = "Liste", agenda = "Agenda", inbox = "Notifs" }

    @Published var view: View = .list
    @Published private(set) var tickets: [Ticket] = []
    @Published private(set) var events: [AgendaEvent] = []
    /// What could not be read: the vault's tasks, the calendar.
    var errors: [String] { [tasksError, calendarError].compactMap { $0 } }
    @Published private(set) var tasksError: String?
    @Published private(set) var calendarError: String?
    @Published private(set) var updatedAt: Date?
    @Published private(set) var isRefreshing = false
    /// The task keys and event ids an action is running on, drawn dimmed until it finishes.
    @Published private(set) var busy: Set<String> = []
    /// A one-line report of the last action, cleared after a few seconds.
    @Published private(set) var notice: String?
    /// The slots Claude proposed, waiting for the user to apply or dismiss them.
    @Published var plan: Plan?
    /// The search query; empty shows everything.
    @Published var query = ""
    /// The keys hidden by hand; their tasks leave the list and are never planned.
    @Published private(set) var hidden: [String] = TicketKeyList.hidden.keys()
    @Published private(set) var isPlanning = false
    /// The notifications of the inbox, newest first, reloaded as soon as the file changes.
    @Published private(set) var inboxItems: [InboxItem] = []

    private(set) var config = Config.load()
    private let calendar = CalendarClient()
    private let inbox = Inbox()
    private var inboxModifiedAt: Date?
    private var tasksModifiedAt: Date?
    private var timer: Timer?
    private var watchTimer: Timer?

    var vault: TaskVault { TaskVault(config: config) }
    var backlog: Backlog { Backlog(tickets: tickets, events: upcoming, projects: [TaskVault.keyPrefix], hiddenKeys: Set(hidden)) }
    /// Upcoming events over the planning horizon: the agenda shows the first days, the backlog
    /// links tasks to their blocks across all of them.
    @Published private(set) var upcoming: [AgendaEvent] = []
    /// The calendars a plan can be written to, and the one chosen, remembered by the app.
    @Published private(set) var writableCalendars: [CalendarClient.WritableCalendar] = []
    // Read from the preferences Lineup kept when it was called BacklogBar until chosen again.
    @Published var planCalendarId: String = UserDefaults.standard.string(forKey: "planCalendarId")
        ?? UserDefaults(suiteName: "io.github.sebferry.backlogbar")?.string(forKey: "planCalendarId") ?? "" {
        didSet { UserDefaults.standard.set(planCalendarId, forKey: "planCalendarId") }
    }
    /// The backlog the views draw: the search applied.
    var visibleBacklog: Backlog { backlog.filtered(by: query) }
    var visibleEvents: [AgendaEvent] {
        let words = searchWords(query)
        return words.isEmpty ? events : events.filter { matchesAll(words, in: [$0.title]) }
    }
    var visibleInbox: [InboxItem] {
        let words = searchWords(query)
        return words.isEmpty ? inboxItems : inboxItems.filter { $0.matches(words) }
    }
    var unreadCount: Int { inboxItems.filter { !$0.isRead }.count }

    func start() {
        // The menu bar label's task can run again when the label redraws; start once.
        guard timer == nil else { return }
        reloadTasks()
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(max(config.refreshMinutes, 1) * 60), repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
        // The skills, Obsidian and other processes change the tasks and post to the inbox at
        // any time; checking their dates every two seconds costs a few stats and shows a change
        // right away.
        reloadInbox()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.reloadInbox()
                self?.reloadTasks()
            }
        }
    }

    private func reloadInbox(force: Bool = false) {
        let modifiedAt = inbox.modifiedAt()
        guard force || modifiedAt != inboxModifiedAt else { return }
        inboxModifiedAt = modifiedAt
        inboxItems = inbox.items()
    }

    /// Reads the open tasks again when a note of the vault changed, or always when forced.
    private func reloadTasks(force: Bool = false) {
        let vault = vault
        let modifiedAt = vault.modifiedAt()
        guard force || modifiedAt != tasksModifiedAt || tasksError != nil else { return }
        tasksModifiedAt = modifiedAt
        hidden = TicketKeyList.hidden.keys()
        do {
            tickets = try vault.openTasks()
            tasksError = nil
        } catch {
            tasksError = "Tâches : \(vault.folder.path) illisible (\(error.localizedDescription))"
        }
        updatedAt = Date()
    }

    /// Reads everything again. Asked while a read runs, it reads once more when that one ends,
    /// so a change made in the meantime is not missed until the next timer tick.
    func refresh() async {
        guard !isRefreshing else {
            refreshesAgain = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            refreshesAgain = false
            await load()
        } while refreshesAgain
    }

    private var refreshesAgain = false

    private func load() async {
        config = Config.load()
        reloadTasks(force: true)
        if await calendar.requestAccess() {
            upcoming = calendar.events(days: max(config.agendaDays, config.planDays))
            let agendaEnd = Calendar.current.date(byAdding: .day, value: max(config.agendaDays, 1), to: Calendar.current.startOfDay(for: Date())) ?? Date()
            events = upcoming.filter { $0.start < agendaEnd }
            writableCalendars = calendar.writableCalendars()
            if !writableCalendars.contains(where: { $0.id == planCalendarId }) {
                planCalendarId = writableCalendars.first?.id ?? ""
            }
            calendarError = nil
        } else {
            calendarError = "Agenda : accès au calendrier refusé (Réglages Système › Confidentialité › Calendriers)"
        }
        updatedAt = Date()
    }

    // MARK: Actions

    /// Closes the task in its note: `status: done` and `done_at` today.
    func closeTicket(_ ticket: Ticket) {
        change(done: "✅ \(ticket.key) terminée") {
            try self.vault.close(key: ticket.key)
        }
    }

    func step(_ ticket: Ticket, by step: Int) {
        guard let target = steppedPriority(ticket.priority, by: step) else { return }
        change(done: "\(ticket.key) : \(ticket.priority) → \(target)") {
            try self.vault.setPriority(key: ticket.key, priority: target)
        }
    }

    /// A quick add: a task in the vault, and a block in the calendar when "@" named a time.
    func add(_ input: String) -> Bool {
        guard let task = parseQuickTask(input, now: localMinute(Date())) else {
            show("Rien à ajouter : le titre est vide")
            return false
        }
        do {
            let key = try vault.create(title: task.title)
            if task.isScheduled, let start = parseLocalMinute(task.at) {
                _ = try calendar.addEvent(
                    title: key,
                    start: start,
                    minutes: 60,
                    calendarId: planCalendarId,
                    url: config.obsidianURL(for: key),
                    notes: nil
                )
            }
            show("📝 \(key) créée\(task.isScheduled ? " et bloquée \(task.at.dropFirst(5))" : "")")
            reloadTasks(force: true)
            Task { await refresh() }
            return true
        } catch {
            show("⚠ Rien ajouté : \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Planning

    /// Plans the unscheduled tickets, highest priority first, up to `maxPlanned`.
    func planAll() {
        runPlan(Array(backlog.unscheduled.prefix(max(config.maxPlanned, 1))))
    }

    func plan(only ticket: Ticket) {
        runPlan([ticket])
    }

    private func runPlan(_ tickets: [Ticket]) {
        guard !tickets.isEmpty, !isPlanning else { return }
        isPlanning = true
        plan = nil
        let now = Date()
        let busy = calendar.events(days: config.planDays, now: now)
            .filter { !$0.isAllDay }
            .map { BusySlot(start: $0.start, end: $0.end, title: $0.title) }
        let planner = Planner(config: config)
        Task {
            do {
                plan = try await planner.plan(tickets: tickets, busy: busy, now: now)
                if plan?.proposals.isEmpty == true { show("Claude n’a trouvé aucun créneau libre") }
            } catch {
                show("⚠ Planification impossible : \(error.localizedDescription)")
            }
            isPlanning = false
        }
    }

    /// Writes the chosen proposals as events of their duration in the chosen calendar, titled
    /// with the task key alone and nothing from the task in them, as the vault asks; the list
    /// files the task under "Dans l'agenda".
    func apply(_ proposals: [PlanProposal]) {
        let calendarId = planCalendarId
        plan = nil
        var failures: [String] = []
        for proposal in proposals {
            guard let start = parseLocalMinute(proposal.at) else {
                failures.append(proposal.key)
                continue
            }
            do {
                _ = try calendar.addEvent(
                    title: proposal.key,
                    start: start,
                    minutes: proposal.minutes,
                    calendarId: calendarId,
                    url: config.obsidianURL(for: proposal.key),
                    notes: nil
                )
            } catch {
                failures.append("\(proposal.key) (\(error.localizedDescription))")
            }
        }
        show(failures.isEmpty ? "📅 \(proposals.count) bloc(s) ajouté(s) à l’agenda" : "⚠ Non planifiés : \(failures.joined(separator: ", "))")
        Task { await refresh() }
    }

    /// Removes a task's block from the calendar; the task goes back to "À planifier".
    func unblock(_ item: Backlog.Blocked) {
        perform(on: item.event.id, done: "\(item.ticket.key) retiré de l’agenda") {
            try self.calendar.removeEvent(id: item.event.id)
        }
    }

    // MARK: Inbox

    func markRead(_ item: InboxItem) {
        changeInbox { try self.inbox.markRead(ids: [item.id]) }
    }

    func markAllRead() {
        changeInbox { try self.inbox.markRead(ids: nil) }
    }

    func dismiss(_ item: InboxItem) {
        changeInbox { try self.inbox.dismiss(ids: [item.id]) }
    }

    func dismissRead() {
        changeInbox { try self.inbox.dismiss(ids: nil) }
    }

    /// Opens the notification's link and marks it read.
    func open(_ item: InboxItem) {
        if let link = item.url, let url = URL(string: link) { NSWorkspace.shared.open(url) }
        markRead(item)
    }

    private func changeInbox(_ work: () throws -> Int) {
        do {
            _ = try work()
        } catch {
            show("⚠ \(error.localizedDescription)")
        }
        reloadInbox(force: true)
    }

    // MARK: Hiding

    /// Takes a task out of the list and out of planning, until it is shown again.
    func hide(_ key: String) {
        change(done: "🙈 \(key) masquée") {
            try TicketKeyList.hidden.add(key)
        }
    }

    func unhide(_ key: String) {
        change(done: "\(key) de nouveau dans la liste") {
            try TicketKeyList.hidden.remove(key)
        }
    }

    /// Opens the task's note in Obsidian.
    func open(_ key: String) {
        if let url = config.obsidianURL(for: key) { NSWorkspace.shared.open(url) }
    }

    func openConfig() {
        _ = Config.load()
        NSWorkspace.shared.open(Config.fileURL)
    }

    // MARK: Setup

    let version = appVersion()
    /// Whether Claude Code runs this app's inbox server; nil until checked.
    @Published private(set) var isMCPInstalled: Bool?
    /// Whether Claude Desktop declares it; nil until checked, or when Claude Desktop is absent.
    @Published private(set) var isDesktopMCPInstalled: Bool?
    @Published private(set) var isInstallingMCP = false

    private var mcpSetup: MCPSetup { MCPSetup(claudePath: config.resolvedClaudePath) }
    private let desktopMCPSetup = DesktopMCPSetup()

    func checkMCP() {
        let command = notifyExecutablePath()
        isDesktopMCPInstalled = desktopMCPSetup.isAppPresent ? desktopMCPSetup.isInstalled(command: command) : nil
        Task { isMCPInstalled = await mcpSetup.isInstalled(command: command) }
    }

    /// Registers the inbox server with Claude Code, for every project, and declares it in
    /// Claude Desktop when it is installed: its chat reads its own list of servers.
    func installMCP() {
        guard !isInstallingMCP else { return }
        isInstallingMCP = true
        let command = notifyExecutablePath()
        Task {
            var failures: [String] = []
            do {
                try await mcpSetup.install(command: command)
            } catch {
                failures.append("Claude Code : \(error.localizedDescription)")
            }
            if desktopMCPSetup.isAppPresent {
                do {
                    try desktopMCPSetup.install(command: command)
                } catch {
                    failures.append("Claude Desktop : \(error.localizedDescription)")
                }
            }
            show(failures.isEmpty
                ? "🔌 Serveur MCP « \(MCPSetup.serverName) » installé\(desktopMCPSetup.isAppPresent ? " ; redémarre Claude Desktop pour le charger" : "")"
                : "⚠ Installation du MCP incomplète : \(failures.joined(separator: " · "))")
            checkMCP()
            isMCPInstalled = await mcpSetup.isInstalled(command: command)
            isInstallingMCP = false
        }
    }

    // MARK: Plumbing

    private func perform(on id: String, done message: String, _ work: @escaping () async throws -> Void) {
        busy.insert(id)
        Task {
            do {
                try await work()
                show(message)
            } catch {
                show("⚠ \(error.localizedDescription)")
            }
            busy.remove(id)
            await refresh()
        }
    }

    /// A change to local files: done at once, then the tasks read again.
    private func change(done message: String, _ work: () throws -> Void) {
        do {
            try work()
            show(message)
        } catch {
            show("⚠ \(error.localizedDescription)")
        }
        reloadTasks(force: true)
    }

    private func show(_ message: String) {
        notice = message
        Task {
            try? await Task.sleep(for: .seconds(5))
            if notice == message { notice = nil }
        }
    }
}
