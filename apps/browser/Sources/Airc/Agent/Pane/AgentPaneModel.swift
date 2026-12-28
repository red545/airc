// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit
import Combine
import SwiftUI

/// When each line of the conversation appeared, and which site and page each step was on, for the pane's step rows,
/// "Done in …" summaries and site chips. agentparallel: one per task (its run's `timeline`), following that run.
final class AgentPaneTimeline: ObservableObject {

    struct Stamp { var at: Date; var host: String?; var url: URL? }
    private(set) var stamps: [UUID: Stamp] = [:]
    /// A run's end (its prompt's id → when the run stopped being active).
    private(set) var ends: [UUID: Date] = [:]
    /// Site icons by host, from every task's pages (sites, not tasks: shared).
    private(set) static var icons: [String: NSImage] = [:]
    @Published private(set) var revision = 0
    private var subs: [AnyCancellable] = []
    private var lastState: AgentRunCenter.State = .idle
    private weak var run: AgentRunCenter?

    init(run: AgentRunCenter) {
        self.run = run
        stamp(run.steps)
        subs.append(run.$steps.sink { [weak self] steps in self?.stamp(steps) })
        subs.append(run.$state.sink { [weak self] s in self?.stateChanged(s) })
    }

    private func stamp(_ steps: [AgentStep]) {
        let now = Date()
        var changed = false
        let window = run?.runWindowID.flatMap { AgentCenter.shared.windows[$0] }
        let pageURL = window?.activeTab?.url
        for s in steps where stamps[s.id] == nil {
            var host: String?
            var url: URL?
            if s.kind == .action {
                host = Self.host(in: s.text) ?? pageURL?.host.map(Self.trimmed)
                if let pageURL, pageURL.host.map(Self.trimmed) == host { url = pageURL }
                if url == nil, let host { url = URL(string: "https://\(host)") }
            }
            stamps[s.id] = Stamp(at: now, host: host, url: url)
            changed = true
        }
        if let window {
            for t in window.tabs {
                if let h = t.tab.url?.host.map(Self.trimmed), let icon = t.tab.favicon, Self.icons[h] == nil { Self.icons[h] = icon; changed = true }
            }
        }
        if changed { revision += 1 }
    }

    private func stateChanged(_ s: AgentRunCenter.State) {
        defer { lastState = s }
        guard lastState.isActive, !s.isActive, let prompt = run?.steps.last(where: { $0.kind == .user && !$0.midRun }) else { return }
        ends[prompt.id] = Date()
        revision += 1
    }

    func at(_ id: UUID) -> Date? { stamps[id]?.at }
    func host(_ id: UUID) -> String? { stamps[id]?.host }
    func url(_ id: UUID) -> URL? { stamps[id]?.url }
    func end(_ promptID: UUID) -> Date? { ends[promptID] }
    func icon(_ host: String?) -> NSImage? { Self.icon(host) }
    static func icon(_ host: String?) -> NSImage? { host.flatMap { icons[$0] } }

    static func trimmed(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }

    /// The site named in a step caption ("Opening shop.example.com", "Opening 127.0.0.1:8080").
    static func host(in caption: String) -> String? {
        for word in caption.split(whereSeparator: { $0 == " " || $0 == "‘" || $0 == "’" || $0 == "“" || $0 == "”" }) {
            let w = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:()"))
            guard w.contains("."), !w.hasPrefix("."), w.first?.isLetter == true || w.first?.isNumber == true else { continue }
            let parts = w.split(separator: ".")
            guard parts.count >= 2, let tld = parts.last?.split(separator: ":").first, tld.count >= 2,
                  w.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == ":" }) else { continue }
            // "1.5" or "3.2s" isn't a site; an IP address is.
            if parts.count == 2, parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) { continue }
            return trimmed(w.lowercased())
        }
        return nil
    }
}

/// One line of the pane's transcript, made from AgentRunCenter's steps.
enum AgentPaneItem: Identifiable, Equatable {
    struct StepRow: Identifiable, Equatable {
        let id: UUID
        var caption: String
        var host: String?
        var detail: String?
        var count = 1
    }

    case prompt(UUID, String)
    case text(UUID, String, final: Bool)
    /// Step rows of a run that's still going; the last row of the last group is the running one.
    case steps(UUID, [StepRow], running: Bool)
    /// A finished run's steps, folded: "Done in 2m 14s · 18 steps · 3 sites".
    case summary(UUID, String, [StepRow])
    case note(UUID, AgentStep.Kind, String, String?)
    case memory(UUID, AgentStep)
    /// The sites a finished run used, under its answer (the answer's id).
    case sites(UUID, [Site])
    /// agentpolish (delight #1): what a finished run did after the person allowed it, above its answer (the answer's id).
    /// `url`: the page the run ended on (Open page).
    case receipt(UUID, AgentReceipt, url: URL?)

    struct Site: Equatable, Hashable { let host: String; let url: URL? }

    var id: String {
        switch self {
        case .prompt(let id, _), .text(let id, _, _), .steps(let id, _, _), .summary(let id, _, _), .note(let id, _, _, _),
             .memory(let id, _): return id.uuidString
        case .sites(let id, _): return "sites-" + id.uuidString
        case .receipt(let id, _, _): return "receipt-" + id.uuidString
        }
    }

    /// The transcript for `steps`: runs split at each prompt; a finished run's steps fold into one summary line.
    /// `waiting`: the last run ended needing the person (agentcopy: its summary says so, not "Done").
    static func make(_ steps: [AgentStep], active: Bool, timeline: AgentPaneTimeline, waiting: Bool = false) -> [AgentPaneItem] {
        var items: [AgentPaneItem] = []
        var runs: [[AgentStep]] = []
        for s in steps {
            // agentflow: a note sent while it worked stays in its run (only a prompt starts one).
            if s.kind == .user && !s.midRun || runs.isEmpty { runs.append([s]) } else { runs[runs.count - 1].append(s) }
        }
        for (n, run) in runs.enumerated() {
            let live = active && n == runs.count - 1
            let prompt = run.first(where: { $0.kind == .user && !$0.midRun })
            let actions = run.filter { $0.kind == .action }
            var folded = false
            var group: [StepRow] = []
            var groupID: UUID?
            // agentpolish (agentuxreview #9): a group the agent has written a sentence after is finished (the pane folds
            // it); only the last group of a live run is the running one.
            func flush(finished: Bool = false) {
                guard let id = groupID, !group.isEmpty else { return }
                items.append(.steps(id, collapseReads(group, keepLast: live && !finished), running: live && !finished))
                group = []
                groupID = nil
            }
            for s in run {
                switch s.kind {
                case .user:
                    // A note sent while it worked comes after the steps before it (and finishes their group).
                    flush(finished: true)
                    items.append(.prompt(s.id, promptText(s.text)))
                case .action:
                    if live {
                        if groupID == nil { groupID = s.id }
                        group.append(StepRow(id: s.id, caption: s.text, host: timeline.host(s.id), detail: s.detail))
                    } else if !folded {
                        folded = true
                        let rows = collapseReads(actions.map { StepRow(id: $0.id, caption: $0.text, host: timeline.host($0.id), detail: $0.detail) }, keepLast: false)
                        items.append(.summary(s.id, summaryLine(run, prompt: prompt, actions: actions, timeline: timeline,
                                                                waiting: waiting && n == runs.count - 1), rows))
                    }
                default:
                    flush(finished: true)
                    switch s.kind {
                    case .say: items.append(.text(s.id, s.text, final: false))
                    case .final: items.append(.text(s.id, s.text, final: true))
                    case .memory: items.append(.memory(s.id, s))
                    default: items.append(.note(s.id, s.kind, s.text, s.detail))
                    }
                }
            }
            flush()
            // What the run did after the person allowed it, above its answer (agentpolish, delight #1).
            if !live, let last = run.last(where: { $0.kind == .final }),
               let r = AgentReceipt.make(decisions: run.filter { $0.kind == .decision }.map(\.text), answer: last.text),
               let i = items.lastIndex(where: { $0.id == last.id.uuidString }) {
                items.insert(.receipt(last.id, r, url: actions.reversed().lazy.compactMap { timeline.url($0.id) }.first), at: i)
            }
            // The sites the run used, under its answer (once it's over).
            if !live, let last = run.last(where: { $0.kind == .final }) {
                var seen = Set<String>()
                let sites = actions.compactMap { a -> Site? in
                    guard let h = timeline.host(a.id), !seen.contains(h) else { return nil }
                    seen.insert(h)
                    return Site(host: h, url: timeline.url(a.id))
                }
                if !sites.isEmpty, let i = items.lastIndex(where: { $0.id == last.id.uuidString }) {
                    items.insert(.sites(last.id, sites), at: i + 1)
                }
            }
        }
        return items
    }

    /// The prompt as the person wrote it (the attached page's line goes to the model, not into the bubble).
    static let pageLine = "\n\nThe page I'm looking at: "
    /// agentmainview: the task works in the person's own tab.
    static let ownPageNote = ". You're working in that tab itself (it's your current tab, already open): read it first; don't open its address again."
    static func promptText(_ t: String) -> String {
        guard let r = t.range(of: pageLine) else { return t }
        return String(t[..<r.lowerBound])
    }

    /// Consecutive reads become one row ("Read 3 pages"), and the same step again one row with a count ("Clicking
    /// ‘Next’ ×3", agentcopy); the running row stays as it is.
    static func collapseReads(_ rows: [StepRow], keepLast: Bool) -> [StepRow] {
        var out: [StepRow] = []
        var bases: [String] = []
        for (i, r) in rows.enumerated() {
            let isRead = r.caption.hasPrefix("Reading")
            let isLast = i == rows.count - 1
            if isRead, !(keepLast && isLast), let prev = out.last, prev.caption.hasPrefix("Read"), prev.detail == nil, r.detail == nil {
                var merged = prev
                merged.count += 1
                merged.caption = "Read \(merged.count) pages"
                out[out.count - 1] = merged
                bases[bases.count - 1] = merged.caption
            } else if !isRead, !(keepLast && isLast), let prev = out.last, bases.last == r.caption, prev.detail == nil, r.detail == nil,
                      prev.host == r.host {
                var merged = prev
                merged.count += 1
                merged.caption = r.caption + " ×\(merged.count)"
                out[out.count - 1] = merged
            } else {
                out.append(r)
                bases.append(r.caption)
            }
        }
        return out
    }

    static func summaryLine(_ run: [AgentStep], prompt: AgentStep?, actions: [AgentStep], timeline: AgentPaneTimeline,
                            waiting: Bool = false) -> String {
        let stopped = run.contains { $0.kind == .info && ($0.text.hasPrefix("Stopped") || $0.text.contains("stopped")) }
            || run.contains { $0.kind == .error }
        var parts: [String] = []
        if waiting, !stopped {
            parts.append("Waiting for you")
        } else if let p = prompt, let start = timeline.at(p.id) {
            let end = timeline.end(p.id) ?? run.compactMap { timeline.at($0.id) }.max() ?? start
            parts.append((stopped ? "Stopped after " : "Done in ") + duration(end.timeIntervalSince(start)))
        } else {
            parts.append(stopped ? "Stopped" : "Done")
        }
        parts.append("\(actions.count) step\(actions.count == 1 ? "" : "s")")
        let sites = Set(actions.compactMap { timeline.host($0.id) })
        if !sites.isEmpty { parts.append("\(sites.count) site\(sites.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    /// "48s", "2m 14s", "1h 3m".
    static func duration(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded()))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }
}

/// A provider row: the pane's first-run card and its provider menu (docs/design/agent-ux.md §8), in the design's order:
/// the person's own Claude Code and Codex (agentcli's AgentCLIDetector says whether each is ready), then the API keys.
struct AgentPaneProvider: Identifiable, Equatable {
    enum Group { case plan, key }
    let id: String
    let name: String
    /// The Connect card's headline (owner, 2026-11-19 20:45: lead with the ChatGPT subscription).
    let title: String
    let subtitle: String
    let status: String
    let ready: Bool
    let group: Group
    /// The button when not ready ("Install…", "Sign in…", "Update…", "Add key…").
    let fix: String?
    /// What to do about it, in words (the CLI's own install or login step).
    let hint: String?
    let selected: Bool
    /// The connect list's one primary button.
    var primary = false

    static func all() -> [AgentPaneProvider] {
        let s = AgentModelSettings.shared
        let backend = s.values.backend
        let current = s.values.provider
        // Owner (2026-11-19 20:45): "Use your ChatGPT subscription" (Codex) first, then your own Claude Code, then keys.
        var out: [AgentPaneProvider] = [AgentCLIKind.codex, .claudeCode].map { k in
            let st = AgentCLIDetector.shared.status(k)
            let fix: String?
            switch st {
            case .ready?: fix = nil
            case .notInstalled?: fix = "Install…"
            case .notLoggedIn?: fix = k == .codex ? "Sign in with ChatGPT" : "Sign in…"
            case .tooOld?: fix = "Update…"
            case .broken?: fix = "Fix…"
            case .checking?, nil: fix = "Check"
            }
            // agentcopy (agentuxreview #7): words, not the CLI's version ("Signed out", not "0.2…"); Settings shows it.
            let status = st.map(Self.words) ?? "Not checked yet"
            return AgentPaneProvider(id: "cli-\(k.rawValue)", name: k.name,
                                     title: k == .codex ? "Use your ChatGPT subscription" : "Your own Claude Code",
                                     subtitle: k == .codex ? "Through your own Codex" : "Uses your Claude account",
                                     status: status, ready: st?.isReady == true, group: .plan, fix: fix, hint: st?.fix(k),
                                     selected: backend.cli == k)
        }
        out += AgentProvider.allCases.map { p in
            let has = s.hasKey(p)
            let model = p == current ? s.model.name : p.defaultModel.name
            return AgentPaneProvider(id: "api-\(p.rawValue)", name: "\(p.name) API key", title: "\(p.name) API key", subtitle: "Billed to your key",
                                     status: has ? "Key \(s.keyHint(p) ?? "") · \(model)" : "No key yet", ready: has, group: .key,
                                     fix: has ? nil : "Add key…", hint: nil, selected: backend == .apiKey && has && p == current)
        }
        // One primary button (agentuxreview #7): the first row that's ready to use, else the first plan whose step can
        // be taken now; every other row's button is secondary.
        if let i = out.firstIndex(where: { $0.fix == nil }) ?? out.firstIndex(where: { $0.group == .plan && $0.fix != "Check" }) {
            out[i].primary = true
        }
        return out
    }

    /// The row's status in words.
    static func words(_ st: AgentCLIStatus) -> String {
        switch st {
        case .checking: return "Checking…"
        case .notInstalled: return "Not installed"
        case .notLoggedIn: return "Signed out"
        case .tooOld: return "Needs an update"
        case .broken: return "Didn't start"
        case .ready(_, _, let account): return "Signed in" + (account.map { " · \($0)" } ?? "")
        }
    }

    var cli: AgentCLIKind? { AgentCLIKind.allCases.first { "cli-\($0.rawValue)" == id } }

    /// Makes this provider the one the next run uses.
    func choose() {
        let s = AgentModelSettings.shared
        if let k = cli { return s.update { $0.backend = k == .claudeCode ? .claudeCode : .codex } }
        if let p = AgentProvider.allCases.first(where: { "api-\($0.rawValue)" == id }) { s.update { $0.backend = .apiKey; $0.provider = p } }
    }

    /// Its set-up step. A CLI's Install… and Sign in… happen in the pane (`model.setUp`): the install command from its
    /// docs, the CLI's own sign-in; "Check" looks again. An API key's field is in Settings › AI › Agent.
    func setUp(in model: AgentPaneModel? = nil) {
        if let k = cli, fix == "Check" { return AgentCLIDetector.shared.check(k, maxAge: 0) }
        if let k = cli, let model, fix == "Install…" || fix?.hasPrefix("Sign in") == true { return model.setUp(k) }
        // An API key: pasted right in the pane (Keychain), Settings › AI › Agent stays the full page.
        if let p = AgentProvider.allCases.first(where: { "api-\($0.rawValue)" == id }), let model, fix != nil { return model.enterKey(p) }
        if let k = cli { AgentCLIDetector.shared.check(k, maxAge: 5) }
        (NSApp.delegate as? AppDelegate)?.showSettings(page: .ai)
    }

    /// Detection runs when the pane opens (never at launch or per keystroke); cached by the detector.
    static func refresh() { AgentCLIKind.allCases.forEach { AgentCLIDetector.shared.check($0) } }
}

/// The pane's state for one window: the field, the attached page, which summaries are open, and what it shows.
final class AgentPaneModel: ObservableObject {
    weak var pane: AgentPaneController?
    @Published var theme: ResolvedTheme?
    @Published var text = ""
    /// The page attached to the next prompt (the window's page when the pane opened; ✕ removes it).
    @Published var page: PageChip?
    @Published var armedStop = false
    /// The keys are on the approval card (a "needs you" click landed here): Return allows once, Esc denies.
    @Published var approvalFocused = false
    /// The live card's picture: one per pane, kept while SwiftUI rebuilds the card (agentux3: never restarts empty).
    lazy var liveView: AgentPaneLiveView = {
        let v = AgentPaneLiveView(frame: .zero)
        v.isPaneOwned = true
        v.source = { [weak self] in self?.run }
        return v
    }()
    @Published var expanded: Set<UUID> = []
    /// The person took the agent's page (Take over): the run is paused for them until Hand back.
    @Published var takenOver: TakenOver?
    @Published var providerRevision = 0
    /// Installing or signing in to Claude Code / Codex, in the pane (nil: not shown).
    @Published var setup: Setup?
    /// Pasting an API key in the pane (nil: not shown).
    @Published var keyEntry: AgentProvider?
    @Published var keyError: String?
    /// The task to send once that provider is ready (typed before it was, or the one that failed signed out).
    private(set) var pendingTask: String?
    private var login: AgentCLILogin?
    /// agentcopy (agentuxreview #7): the tab Sign in opened for the CLI's sign-in page (closed once signed in).
    private var signInTab: (id: String, host: String?)?
    /// The field's text on the last send (↑ recalls it; Try again sends it again).
    private(set) var lastPrompt: String?
    private var removedChipForTab: String?
    private var subs: [AnyCancellable] = []

    struct PageChip: Equatable { let tabID: String; let title: String; let url: URL }
    struct TakenOver: Equatable {
        let title: String
        let url: URL?
        /// The person's tab the page became, and the agent tab it was (Hand back moves the same page back).
        var tabID: String? = nil
        var agentTabID: Int? = nil
    }

    /// The pane's Install… / Sign in… card for one CLI.
    struct Setup: Equatable {
        enum Step: Equatable {
            /// Not installed: the documented command, Copy, Open Terminal with this command, Check again.
            case install
            /// It's on this Mac now: Use it.
            case found
            /// Signed out: Sign in… starts the CLI's own sign-in.
            case signIn
            /// The CLI's sign-in is open (in Terminal, or its page in a tab): waiting for it to report ready.
            case waiting(browser: URL?)
            case failed(String)
        }
        let kind: AgentCLIKind
        var step: Step
    }

    /// agentparallel: the task this pane shows in the window's current Space. Other tasks keep running; picking one
    /// shows it. agentpanescope: each Space of the window remembers its own (`spaceChanged`).
    @Published private(set) var run: AgentRunCenter
    var timeline: AgentPaneTimeline { run.timeline }
    /// Take overs of the tasks this pane showed (the banner belongs to its task).
    private var takenOvers: [ObjectIdentifier: TakenOver] = [:]
    private var runSubs: [AnyCancellable] = []

    /// agentpanescope: what the pane showed in a Space the window left (docs/design/agent-ux.md §3: the shown task is
    /// per window and Space). An empty task isn't kept (that Space gets the empty state again); the field's text is.
    private struct SpaceState {
        weak var run: AgentRunCenter?
        var text: String
    }
    private var spaceStates: [String: SpaceState] = [:]
    /// The Space `run` and `text` belong to.
    private(set) var spaceID: String?

    /// Whether this pane shows `r` now or keeps it for another of its window's Spaces (an empty draft it keeps isn't
    /// handed to another pane or forgotten).
    func holds(_ r: AgentRunCenter) -> Bool { run === r || spaceStates.values.contains { $0.run === r } }

    /// The window switched Space: the pane keeps the old Space's task and text, and shows the new Space's (its last
    /// task if it's still there, else the empty state). Tasks keep running whichever Space shows them.
    func spaceChanged(to id: String) {
        guard id != spaceID else { return }
        defer { spaceID = id }
        guard let old = spaceID else { return }
        spaceStates[old] = SpaceState(run: run.steps.isEmpty && !run.isBusy ? nil : run, text: text)
        let saved = spaceStates.removeValue(forKey: id)
        let kept = saved?.run.flatMap { r in AgentTaskCenter.shared.runs.contains { $0 === r } ? r : nil }
        if let kept {
            show(kept)
        } else if !run.steps.isEmpty || run.isBusy {
            show(AgentTaskCenter.shared.draft(latest: false))
        }
        text = saved?.text ?? ""
        AgentCenter.shared.onEvent?("pane-space \(id.prefix(8)): \(kept.map { "task \($0.taskID.prefix(8))" } ?? "empty")")
    }

    /// The window's first Space (the pane was made there).
    func start(in id: String) { if spaceID == nil { spaceID = id } }

    init() {
        run = AgentTaskCenter.shared.draft()
        bindRun()
        subs.append(NotificationCenter.default.publisher(for: AgentModelSettings.changed).sink { [weak self] _ in self?.providerRevision += 1 })
        subs.append(NotificationCenter.default.publisher(for: AgentCLIDetector.changed).sink { [weak self] _ in
            self?.providerRevision += 1
            self?.setupStatusChanged()
        })
        // Back from Terminal or the CLI's sign-in page: look again (design §8: re-check when Airc becomes active).
        subs.append(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).sink { [weak self] _ in self?.recheckSetup() })
        subs.append(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification).sink { [weak self] n in
            guard let self, let w = n.object as? NSWindow, w === self.controller?.window else { return }
            self.recheckSetup()
        })
    }

    var controller: WindowController? { pane?.controller }

    private func bindRun() {
        runSubs = []
        // The approval answered (anywhere): the keys go back to the composer.
        runSubs.append(run.$approval.sink { [weak self] a in
            guard a == nil, let self, self.approvalFocused else { return }
            self.approvalFocused = false
            self.pane?.focus()
        })
        // The shown task's changes redraw the pane (its views observe the model).
        runSubs.append(run.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        runSubs.append(run.timeline.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
    }

    /// Shows this task in the pane (a task row, a card, "needs you", the bar on its page). Its draft, if empty, is let go.
    func show(_ r: AgentRunCenter) {
        guard r !== run else { return }
        takenOvers[ObjectIdentifier(run)] = takenOver
        let old = run
        run = r
        takenOver = takenOvers.removeValue(forKey: ObjectIdentifier(r))
        approvalFocused = false
        armedStop = false
        expanded = []
        bindRun()
        if old.steps.isEmpty, !old.isBusy, !AgentPaneController.shows(old) { AgentTaskCenter.shared.forget(old) }
        pane?.taskShown()
    }

    /// Shown or re-shown in a window: the window's page becomes the chip (unless removed for this tab).
    func windowOpened(from c: WindowController) {
        AgentPaneProvider.refresh()
        guard let id = c.shownTabID, let tab = c.store.tab(id), let url = URL(string: tab.url), ["http", "https", "file"].contains(url.scheme ?? "") else {
            page = nil
            return
        }
        if removedChipForTab == id { return }
        page = PageChip(tabID: id, title: tab.title.isEmpty ? (url.host ?? url.absoluteString) : tab.title, url: url)
    }

    func paneHidden() { armedStop = false }

    func releasedTab(_ id: String) {
        if page?.tabID == id { removedChipForTab = id; page = nil }
        if takenOver?.tabID == id { takenOver = nil }
        takenOvers = takenOvers.filter { $0.value.tabID != id }
    }

    func removeChip() {
        if let c = controller, let id = page?.tabID, AgentMainView.shared.isHosted(id),
           AgentMainView.shared.entry(tabID: id, in: c) == nil {
            return AgentMainView.shared.release(id, in: c)
        }
        removedChipForTab = page?.tabID
        page = nil
    }

    // MARK: State

    enum Mode: Equatable { case connect, newTask, conversation }

    var connected: Bool { _ = providerRevision; return run.hasKey }

    var mode: Mode {
        if !run.steps.isEmpty { return .conversation }
        return connected ? .newTask : .connect
    }

    var title: String {
        guard let first = run.steps.first(where: { $0.kind == .user && !$0.midRun })?.text else { return connected ? "New task" : "Airc Agent" }
        return AgentTaskTitle.make(first)
    }

    var placeholder: String {
        if run.queuedPrompt != nil { return "Queued: it starts when a running task ends" }
        if run.approval != nil { return "Or tell it what to change…" }
        if run.state.isActive { return "Tell it something while it works…" }
        if run.steps.isEmpty { return "Ask Airc to…" }
        return "Reply…"
    }

    /// The banner at the end of the transcript, for a run that failed (`isError`, red) or stopped at the person's own
    /// step cap (calm, with Continue). It replaces that run's last line, so the reason shows once.
    /// `raw`: the run's own line it replaces. `switchTo`: another ready way to connect ("Use Claude Code instead").
    struct Problem: Equatable {
        let message: String; let detail: String?; let retry: Bool; let continues: Bool; let settings: Bool; var isError = true
        var raw: String? = nil
        var switchTo: AgentPaneProvider? = nil
    }

    /// agentcopy (agentuxreview #5): a failure in the person's words (a plan's limit with its reset time, a busy
    /// service, a CLI that quit), never the provider's own text or links; Try again only when it can work; Open Settings
    /// only for a key.
    func problem(now: Date = Date()) -> Problem? {
        switch run.state {
        case .failed(let m):
            let f = run.failure ?? AgentFailure.classify(m, provider: AgentModelSettings.shared.values.backend.cli?.name ?? AgentModelSettings.shared.values.provider.name)
            let other = f.kind == .signedOut ? nil : providers.first { $0.ready && !$0.selected }
            let canAsk = lastPrompt != nil || lastUserText != nil
            return Problem(message: f.message(now: now), detail: f.detail(now: now, hasOtherProvider: other != nil),
                           retry: canAsk && f.canRetry(now: now), continues: false, settings: f.kind == .keyRefused,
                           raw: m, switchTo: canAsk ? other : nil)
        case .stopped(let why) where why.contains("limit") || why.contains("Continue"):
            return Problem(message: why, detail: nil, retry: false, continues: true, settings: false, isError: false, raw: why)
        default:
            return nil
        }
    }
    var problem: Problem? { problem() }

    /// agentcopy (agentuxreview #4): the run ended needing the person (its page wants a sign-in, its answer asks
    /// something): the pane's card above the field.
    var need: AgentRunCenter.Need? { run.state == .done ? run.need : nil }

    /// The card's Continue: the person did what the page needed; the agent goes on in the same tab.
    func continueAfterNeed() {
        guard let n = need, n.kind == .page else { return }
        let extra = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        var msg = "I've done what the page needed (\(n.what.prefix(1).lowercased() + n.what.dropFirst())). Go on with the task: read the page again first."
        if !extra.isEmpty { msg += " " + extra }
        ask(msg)
    }

    /// The card's Show page: the task's page in the main view.
    func showNeedPage() { _ = AgentMainView.shared.bringBack(run) }

    private var lastUserText: String? { run.steps.last(where: { $0.kind == .user && !$0.midRun })?.text }

    var items: [AgentPaneItem] {
        var items = AgentPaneItem.make(run.steps, active: run.state.isActive, timeline: timeline, waiting: need != nil)
        // The banner at the end says why the run ended: the same line isn't repeated above it. (The step stays in the
        // run, so its summary still reads "Stopped after …".)
        if let p = problem, let i = items.lastIndex(where: {
            if case .note(_, let kind, let text, _) = $0 { return (kind == .info || kind == .error) && (text == p.message || text == p.raw) }
            return false
        }) { items.remove(at: i) }
        return items
    }

    /// The transcript ends in step rows (no "Thinking…" under them).
    var lastItemIsSteps: Bool {
        if case .steps? = items.last { return true }
        return false
    }

    /// Suggestions for a new task (static rules on the attached page; no model call).
    var suggestions: [String] {
        if let p = page, let host = p.url.host.map(AgentPaneTimeline.trimmed) {
            return ["Summarize this page", "Find the contact details on \(host)", "Compare this with two alternatives"]
        }
        return ["Find a quiet café near me that's open now", "Compare three noise-cancelling headphones under €300",
                "Check the weather for the weekend and suggest a hike"]
    }

    /// "1m 12s · 14 steps" while running.
    var progress: String? {
        guard run.state.isActive, let start = run.startedAt else { return nil }
        return AgentPaneItem.duration(Date().timeIntervalSince(start)) + " · \(run.stepCount) step\(run.stepCount == 1 ? "" : "s")"
    }

    var providers: [AgentPaneProvider] { _ = providerRevision; return AgentPaneProvider.all() }

    /// The pill's label: "Anthropic · Claude Opus 5.5".
    var providerLabel: String {
        _ = providerRevision
        guard let p = providers.first(where: \.selected) else { return "Connect your AI" }
        if p.cli != nil { return p.name }
        return p.name.replacingOccurrences(of: " API key", with: "") + " · " + AgentModelSettings.shared.model.name
    }

    // MARK: Actions

    /// ✎ New: an empty task in this pane; the tasks that run go on (agentparallel).
    func newTask() {
        cancelSetup()
        if !run.steps.isEmpty || run.isBusy { show(AgentTaskCenter.shared.draft()) }
        takenOver = nil
        expanded = []
        if let c = controller { removedChipForTab = nil; windowOpened(from: c) }
    }

    /// Send the field (or `override`). Not connected: the text stays and the top provider's setup opens.
    func send(_ override: String? = nil) {
        let typed = (override ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        guard connected else {
            if override != nil { text = typed }
            pendingTask = typed
            // The selected CLI if it's the one that isn't ready, else the top row (design §3: Send opens its Set up).
            let p = providers.first { $0.selected && !$0.ready } ?? providers.first
            p?.setUp(in: self)
            return
        }
        // A pending approval: sending is Deny plus this text (sent once the run has stopped).
        if run.approval != nil {
            run.answerApproval(allow: false)
            text = ""
            return after { self.ask("Not like that: " + typed) }
        }
        // agentflow (design §3): while it works, ↩ sends at the next step: a pending bubble until the agent gets it.
        if run.isBusy {
            run.queueNote(typed)
            text = ""
            return
        }
        guard run.canSend else { return }
        text = ""
        ask(typed)
    }

    /// ⌘↩: while it works, stop the current step at once and send the field now (anything still pending goes first).
    func sendNow() {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard run.isBusy, run.approval == nil, connected else { return send() }
        guard !typed.isEmpty else { return }
        text = ""
        run.stop()
        after { self.ask(typed) }
    }

    /// A pending bubble's ✎ (or a click on it): its text back in the field, out of the queue.
    func editNote(_ id: UUID) {
        guard let t = run.takeNote(id) else { return }
        text = text.isEmpty ? t : t + "\n" + text
        pane?.focus()
    }

    func removeNote(_ id: UUID) { run.removeNote(id) }

    /// Under the field while a message would wait for the next step.
    var sendHint: String? {
        guard run.isBusy, run.approval == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return "↩ sends at the next step · ⌘↩ now"
    }

    /// The Command Bar's task: sent now if the agent is free and connected, else left in the field.
    /// `newTask`: a new task from outside the pane (⌘T → Ask, a task view): it gets its own conversation; the tasks that
    /// run go on (agentparallel).
    func ask(_ typed: String, newTask: Bool = false) {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if newTask, connected, !run.steps.isEmpty || run.isBusy { show(AgentTaskCenter.shared.draft()) }
        guard connected, run.canSend, let p = pane?.profile() else { text = t; return }
        lastPrompt = t
        var prompt = t
        // agentmainview: a task about the page the person is on works in that very tab (its glow shows it); any other
        // task gets a new tab of its own, selected in the main view.
        var own: String?
        if let chip = page, run.steps.isEmpty {
            // The page the person looks at: its title and address.
            prompt += AgentPaneItem.pageLine + "“\(chip.title)” — \(chip.url.absoluteString)"
            if AgentMainView.isAboutPage(t), controller?.engineTab(for: chip.tabID) != nil {
                own = chip.tabID
                prompt += AgentPaneItem.ownPageNote
            }
        }
        if takenOver != nil { AgentMainView.shared.endTakeOver(run) }
        takenOver = nil
        if let c = controller {
            AgentAttention.taskAsked(in: c, run: run)
            if !run.state.isActive { AgentMainView.shared.willAsk(run, in: c, page: own) }
        }
        run.ask(prompt, profileID: p.id, profileName: p.name)
    }

    func stop() { run.stop() }

    func retry() {
        guard let t = lastPrompt ?? lastUserText else { return }
        ask(t)
    }

    /// Another provider for the next run, then the same task again.
    func switchProvider(_ p: AgentPaneProvider, retrying: Bool) {
        if setup?.kind == p.cli || p.cli == nil { cancelSetup() }
        p.choose()
        providerRevision += 1
        if retrying { retry() }
    }

    /// ↑ in an empty field.
    func recall() { if text.isEmpty, let t = lastPrompt { text = t } }

    /// Runs `then` once the run has settled (after a Stop or Deny).
    private func after(_ then: @escaping () -> Void) {
        var tries = 0
        func check() {
            tries += 1
            if run.canSend || tries > 40 { return then() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: check)
        }
        check()
    }

    // MARK: Install and sign in (Claude Code, Codex)

    /// The pane's card for `kind`: install when it isn't on this Mac, sign in when it's signed out.
    func setUp(_ kind: AgentCLIKind) {
        keyEntry = nil
        let st = AgentCLIDetector.shared.status(kind)
        switch st {
        case .notLoggedIn?: setup = Setup(kind: kind, step: .signIn)
        case .ready?: setup = Setup(kind: kind, step: .found)
        default: setup = Setup(kind: kind, step: .install)
        }
        AgentCenter.shared.onEvent?("cli-setup \(kind.rawValue) \(setup.map { "\($0.step)" } ?? "")")
    }

    var setupCommand: String? { setup.map { $0.kind.install.command } }

    func copySetupCommand() {
        guard let c = setupCommand else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(c, forType: .string)
    }

    func openSetupInTerminal() {
        guard let k = setup?.kind else { return }
        if !AgentCLISetupFiles.openInstall(k) { setup?.step = .failed("Couldn't open Terminal. Copy the command and run it in Terminal.") }
    }

    func openSetupDocs() {
        guard let k = setup?.kind, let c = controller else { return }
        c.navigate(to: k.install.docs, newTab: true)
    }

    /// Check again (and on focus): the CLI's status, read fresh.
    func recheckSetup() {
        guard let s = setup else { return }
        switch s.step {
        case .install, .found, .signIn, .failed: AgentCLIDetector.shared.check(s.kind, maxAge: 0, freshPATH: true)
        case .waiting: break
        }
    }

    private func setupStatusChanged() {
        guard var s = setup, let st = AgentCLIDetector.shared.status(s.kind), st != .checking else { return }
        switch s.step {
        case .install:
            if st != .notInstalled { s.step = .found }
        case .found, .failed:
            if st == .notInstalled { s.step = .install }
        case .signIn, .waiting:
            break
        }
        if s != setup { setup = s }
    }

    /// Use it: the CLI becomes the agent's backend; signed out, its sign-in comes next; ready, the waiting task goes.
    func useSetup() {
        guard let k = setup?.kind else { return }
        AgentModelSettings.shared.update { $0.backend = k == .claudeCode ? .claudeCode : .codex }
        providerRevision += 1
        switch AgentCLIDetector.shared.status(k) {
        case .ready?: setupDone()
        case .notLoggedIn?: setup = Setup(kind: k, step: .signIn)
        default: AgentCLIDetector.shared.check(k, maxAge: 0)
        }
    }

    /// Sign in…: the CLI's own sign-in (Terminal for Claude Code; Codex's page in a normal tab). Airc never sees it.
    func signIn() {
        guard let k = setup?.kind else { return }
        guard let path = AgentCLIDetector.shared.status(k)?.path else {
            // Still checking (the banner's Sign in… looks again): go on once the CLI's path is known.
            AgentCLIDetector.shared.check(k, maxAge: 0) { [weak self] s in
                guard let self, self.setup?.kind == k else { return }
                if s.path != nil { self.signIn() } else { self.setup = Setup(kind: k, step: .install) }
            }
            return
        }
        login?.cancel()
        let l = AgentCLILogin(kind: k, executable: path)
        login = l
        l.onRoute = { [weak self] route in
            guard let self, self.login === l else { return }
            if case .browser(let url) = route {
                self.setup = Setup(kind: k, step: .waiting(browser: url))
                self.controller?.navigate(to: url, newTab: true)
                if let id = self.controller?.shownTabID { self.signInTab = (id, url.host) }
            } else {
                self.setup = Setup(kind: k, step: .waiting(browser: nil))
            }
        }
        l.onDone = { [weak self] ok, why in
            guard let self, self.login === l else { return }
            self.login = nil
            if ok { return self.setupDone() }
            self.setup = why.map { Setup(kind: k, step: .failed($0)) } ?? Setup(kind: k, step: .signIn)
        }
        setup = Setup(kind: k, step: .waiting(browser: nil))
        AgentModelSettings.shared.update { $0.backend = k == .claudeCode ? .claudeCode : .codex }
        l.start()
    }

    /// "Open the sign-in page again" (Codex's page in a tab).
    func reopenSignInPage() {
        guard case .waiting(let url?)? = setup?.step else { return }
        controller?.navigate(to: url, newTab: true)
    }

    func cancelSetup() {
        login?.cancel()
        login = nil
        signInTab = nil
        setup = nil
        keyEntry = nil
        keyError = nil
        pendingTask = nil
    }

    /// "Other ways to connect" under a set-up card: the list again; the typed task still waits for whichever is ready.
    func cancelSetupKeepingTask() {
        let t = pendingTask
        cancelSetup()
        pendingTask = t
    }

    // MARK: An API key, in the pane

    /// "Add key…": the key field in the pane (the task typed so far waits for it).
    func enterKey(_ p: AgentProvider) {
        login?.cancel()
        login = nil
        setup = nil
        keyError = nil
        keyEntry = p
        AgentCenter.shared.onEvent?("key-entry \(p.rawValue)")
    }

    /// Save: into the Keychain (memory only in scripted runs), that provider becomes the agent's, the waiting task goes.
    func saveKey(_ raw: String) {
        guard let p = keyEntry else { return }
        let k = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.count >= 20, !k.contains(" ") else { keyError = "That doesn't look like a \(p.name) API key."; return }
        guard AgentModelSettings.shared.setKey(k, for: p) else { keyError = "The Keychain didn't save it. Try again, or use Settings › AI."; return }
        AgentModelSettings.shared.update { $0.backend = .apiKey; $0.provider = p }
        keyEntry = nil
        keyError = nil
        providerRevision += 1
        AgentCenter.shared.onEvent?("key-saved \(p.rawValue)")
        guard let t = pendingTask else { return }
        pendingTask = nil
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == t { text = "" }
        if !run.state.isActive { ask(t) }
    }

    /// "Get a key": the provider's key page in a tab.
    func openKeyPage() {
        guard let p = keyEntry, let u = URL(string: p.keyPage) else { return }
        controller?.navigate(to: u, newTab: true)
    }

    /// Signed in: the sign-in tab Airc opened goes, while it's still on the provider's page or the CLI's own "signed
    /// in" page (loopback); a tab the person took elsewhere stays.
    private func closeSignInTab() {
        guard let t = signInTab, let c = controller else { return }
        signInTab = nil
        guard let tab = c.store.tab(t.id), let host = URL(string: tab.url)?.host else { return }
        let loopback = host == "localhost" || host == "127.0.0.1" || host == "::1"
        guard loopback || host == t.host || (t.host.map { host.hasSuffix("." + $0) || $0.hasSuffix("." + host) } ?? false) else { return }
        c.closeTab(t.id)
        AgentCenter.shared.onEvent?("cli-signin-tab closed")
    }

    /// Ready: the card goes, and the task that waited for it starts.
    private func setupDone() {
        guard let k = setup?.kind else { return }
        setup = nil
        closeSignInTab()
        AgentModelSettings.shared.update { $0.backend = k == .claudeCode ? .claudeCode : .codex }
        providerRevision += 1
        AgentCenter.shared.onEvent?("cli-setup-done \(k.rawValue)")
        guard let t = pendingTask else { return }
        pendingTask = nil
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == t { text = "" }
        if run.state.isActive { return }
        ask(t)
    }

    /// The error banner's Sign in…: the failed task is sent again once signed in.
    func signInAfterFailure(_ kind: AgentCLIKind) {
        pendingTask = lastPrompt ?? lastUserText.map(AgentPaneItem.promptText)
        setup = Setup(kind: kind, step: .signIn)
        AgentCLIDetector.shared.check(kind, maxAge: 0)
    }

    /// The CLI a failed run needs signed in (its run ended signed out).
    var signInNeeded: AgentCLIKind? {
        guard case .failed(let m) = run.state, let k = AgentModelSettings.shared.values.backend.cli else { return nil }
        if m == k.loginHint || AgentCLIAuth.looksLikeLogin(m) || m.contains("signed out") { return k }
        if case .notLoggedIn? = AgentCLIDetector.shared.status(k) { return k }
        return nil
    }

    // MARK: The live page

    /// The Agents folder row of the run's current page.
    var liveRowID: String? {
        guard let w = run.runWindowID else { return nil }
        let rows = AgentActivity.shared.model.rows.filter { $0.window == w && $0.isLive }
        let active = AgentCenter.shared.windows[w]?.activeTabID
        return (rows.first { $0.tab == active } ?? rows.last)?.id
    }

    func openWatch() {
        // agentmainview: the run's page is a tab of the person's window: back into the main view.
        if AgentMainView.shared.bringBack(run) { return }
        guard let id = liveRowID else { return }
        controller?.sidebar.agents.openWatch(id)
    }

    /// Take over: the agent's page becomes this window's tab; the task waits for Hand back.
    func takeOver() {
        // The page is the person's: its keys too (the field's focus keep ends).
        pane?.endFocusKeep()
        if let c = controller, let h = AgentMainView.shared.takeOver(run, in: c) {
            // The page is already the person's tab in the main view: it's theirs at once, where it is.
            takenOver = TakenOver(title: h.title.isEmpty ? (h.url?.host ?? "the page") : h.title, url: h.url, tabID: h.tabID,
                                  agentTabID: h.agentTabID)
            if run.state.isActive { run.stop("You took over the page.") }
            return
        }
        guard let id = liveRowID, let c = controller, let row = AgentActivity.shared.model.row(id) else { return }
        let url = row.url
        let title = row.title.isEmpty ? (url?.host ?? "the page") : row.title
        let before = c.shownTabID
        c.sidebar.agents.takeOver(id)
        // The page is this window's shown tab now (AgentCenter.takeOver shows it); nil if it couldn't move.
        let tab = c.shownTabID != before ? c.shownTabID : nil
        takenOver = TakenOver(title: title, url: url, tabID: tab, agentTabID: row.tab)
        if run.state.isActive { run.stop("You took over the page.") }
    }

    /// Hand back: the same page (its history, scroll and typed text) goes back into the agent's window, and the agent
    /// goes on from it as the person left it.
    func handBack() {
        guard let t = takenOver else { return }
        let extra = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        takenOver = nil
        var msg: String
        if let tabID = t.tabID, let c = controller, c.engineTab(for: tabID) != nil {
            let agentTab = t.agentTabID
            run.handBack = { [weak self, weak c] w in
                guard let c else { return }
                // agentmainview: the tab stays where it is (the main view); it's the agent's again.
                if let why = AgentMainView.shared.handBack(tabID, from: c, into: w, as: agentTab) {
                    c.showToast(why)
                    self?.handBackFailed = why
                }
            }
            msg = "I used the page myself and handed it back: it's the current tab of your window again, as I left it"
            if let u = t.url { msg += " (it was \(u.absoluteString))" }
            msg += ". Read it again (read_page or a screenshot) before continuing; don't open its address again."
        } else {
            // The person closed the tab: the agent opens the address again.
            msg = "I used the page myself and handed it back"
            if let u = t.url { msg += " (\(u.absoluteString))" }
            msg += ". Open it again and read it before continuing."
        }
        if !extra.isEmpty { msg += " " + extra }
        after { self.ask(msg) }
    }

    /// Why the last Hand back couldn't move the page (checks).
    private(set) var handBackFailed: String?

    func stopTask() {
        if takenOver != nil { AgentMainView.shared.endTakeOver(run) }
        takenOver = nil
        run.stop()
    }

    /// A site chip: that site in a normal tab of this Space.
    func open(_ site: AgentPaneItem.Site) {
        guard let c = controller, let url = site.url ?? URL(string: "https://\(site.host)") else { return }
        c.navigate(to: url, newTab: true)
    }

    func openAllTasks() { controller.map { AgentTasksPage.open(in: $0) } }

    func copyAnswer() {
        guard let t = run.steps.last(where: { $0.kind == .final })?.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
    }

    /// The receipt's Open page (agentpolish): the task's own tab when it's still there, else the page in a new tab.
    func openReceiptPage(_ url: URL) {
        if AgentMainView.shared.bringBack(run) { return }
        controller?.navigate(to: url, newTab: true)
    }

    func copyReceipt(_ r: AgentReceipt) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(r.copyText, forType: .string)
    }
}
