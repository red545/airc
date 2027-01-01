// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit
import SwiftUI

/// The pane's SwiftUI content (docs/design/agent-ux.md §3, mockups M1–M3): header, live page card, transcript with the
/// step rail, the approval pinned above the composer, and the composer.
struct AgentPaneRoot: View {
    @ObservedObject var model: AgentPaneModel
    @Environment(\.aircTheme) private var envTheme

    var body: some View {
        if let t = model.theme { AgentPaneView(model: model).environment(\.aircTheme, t) } else { AgentPaneView(model: model) }
    }
}

struct AgentPaneView: View {
    @ObservedObject var model: AgentPaneModel
    /// agentparallel: the task this pane shows (the model passes its changes on).
    private var run: AgentRunCenter { model.run }
    private var timeline: AgentPaneTimeline { model.timeline }
    @Environment(\.aircTheme) private var theme
    /// agentmainview: bumped when the run's page moves in or out of the main view (the card shows only while away).
    @State private var mainRevision = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            switch model.mode {
            case .connect: ScrollView { connect.padding(16) }.frame(maxHeight: .infinity)
            case .newTask: ScrollView { newTask.padding(16) }.frame(maxHeight: .infinity)
            case .conversation: conversation
            }
            if let a = run.approval { AgentPaneApproval(run: run, request: a, focused: model.approvalFocused).padding(.horizontal, 12).padding(.bottom, 8).transition(.move(edge: .bottom).combined(with: .opacity)) }
            if let t = model.takenOver { takenOverBanner(t).padding(.horizontal, 12).padding(.bottom, 8) }
            if model.takenOver == nil, run.approval == nil, let n = model.need, n.kind == .page {
                needCard(n).padding(.horizontal, 12).padding(.bottom, 8).transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let s = model.setup { AgentPaneSetupCard(setup: s, model: model).padding(.horizontal, 12).padding(.bottom, 8) }
            if let p = model.keyEntry { AgentPaneKeyCard(provider: p, model: model).padding(.horizontal, 12).padding(.bottom, 8) }
            AgentPaneComposer(model: model)
        }
        .background(theme.surface.color)
        .animation(.easeOut(duration: 0.18), value: run.approval)
        .onReceive(NotificationCenter.default.publisher(for: AgentMainView.changed)) { _ in mainRevision += 1 }
        .testAnchor("agentpane")
        .testAnchorRoot()
    }

    // MARK: Header (44 pt)

    private var header: some View {
        HStack(spacing: 4) {
            Text(model.title).aircFont(AircFont.body).fontWeight(.semibold).foregroundStyle(theme.surfaceText.color)
                .lineLimit(1).truncationMode(.tail).testAnchor("agentpane.title")
            Spacer(minLength: 8)
            // A finished task no longer has a live preview, but still owns
            // its page. Keep one action visible even with the transcript scrolled.
            if model.takenOver == nil, model.need?.kind != .page,
               let entry = AgentMainView.shared.entry(for: run),
               !run.state.isActive || model.controller.map({ AgentMainView.shared.runShown(run, in: $0) }) == true {
                Button("Take over") {
                    guard let page = entry.page, let c = model.controller else { return }
                    AgentMainView.shared.takeOver(run, page: page, in: c)
                }
                .buttonStyle(.airc(.secondary, size: .small))
                .help("Use this tab yourself")
                .testAnchor("agentpane.takePage")
            }
            iconButton("clock.arrow.circlepath", "All tasks", anchor: "agentpane.history") { model.openAllTasks() }
            iconButton("square.and.pencil", "New task (⇧⌥⌘A)", anchor: "agentpane.new") { model.newTask() }
                .disabled(run.steps.isEmpty && !run.state.isActive)
            iconButton("xmark", "Close (⌥⌘A)", anchor: "agentpane.close") { model.pane?.close() }
        }
        .padding(.leading, 14).padding(.trailing, 8)
        .frame(height: 44)
    }

    private func iconButton(_ symbol: String, _ help: String, anchor: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.surfaceTextSecondary.color)
        .help(help)
        .accessibilityLabel(help)
        .testAnchor(anchor)
    }

    // MARK: Empty states

    private var newTask: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 40)
            mark
            Text("What should Airc do?").aircFont(AircFont.title3).foregroundStyle(theme.surfaceText.color)
            Text("It works in your signed-in sites, in the background. It asks before paying, sending, posting or deleting.")
                .aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
            VStack(spacing: 6) {
                ForEach(Array(model.suggestions.enumerated()), id: \.offset) { n, s in
                    Button { model.text = s; model.pane?.focus() } label: {
                        Text(s).aircFont(AircFont.body).foregroundStyle(theme.surfaceText.color).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.surfaceBorder.color))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .testAnchor("agentpane.suggestion.\(n)")
                }
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .testAnchor("agentpane.newtask")
    }

    private var mark: some View {
        Image(systemName: "sparkles").font(.system(size: 18, weight: .medium)).foregroundStyle(theme.accent.color)
            .frame(width: 40, height: 40).background(RoundedRectangle(cornerRadius: 10).fill(theme.tileFill.color))
    }

    private var connect: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 30)
            mark
            Text("Connect your AI").aircFont(AircFont.title3).foregroundStyle(theme.surfaceText.color)
            Text("Use your ChatGPT subscription through your own Codex, your own Claude Code, or an API key. Airc never sees your sign-in.")
                .aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            // agentcopy (agentuxreview #7): Return with nothing connected opens that provider's set-up card below; the
            // list folds away (no second "Sign in with ChatGPT"), with a way back to the other choices.
            if model.setup == nil {
                VStack(spacing: 8) {
                    ForEach(model.providers) { p in AgentPaneProviderRow(provider: p, model: model) }
                }
                .padding(.top, 6)
            } else {
                Button("Other ways to connect") { model.cancelSetupKeepingTask() }.buttonStyle(.plain)
                    .aircFont(AircFont.callout).foregroundStyle(theme.accentText.color).padding(.top, 6)
                    .testAnchor("agentpane.connect.others")
            }
            Text("Claude Code and Codex run on this Mac with your own sign-in. Airc gives them only its browser tools; your tasks and the pages they read go to that provider under your agreement with it.")
                .aircFont(AircFont.caption).foregroundStyle(theme.surfaceTextTertiary.color).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .testAnchor("agentpane.connect")
    }

    // MARK: The conversation

    private var conversation: some View {
        VStack(spacing: 0) {
            // The live page stays put above the transcript (it scrolled away under new steps, and under a click).
            // agentmainview: only while the page isn't in this window's main view (the person looks at another tab);
            // a click on it brings the page back.
            if run.state.isActive || run.approval != nil, model.takenOver == nil, run.runWindowID != nil,
               !(mainRevision >= 0 && model.controller.map { AgentMainView.shared.runShown(model.run, in: $0) } == true) {
                // agentpolish (agentuxreview #9): in a short pane the card is its caption strip only, so the transcript
                // keeps the room.
                AgentPaneLiveCard(model: model, roomy: paneHeight >= Self.roomForLivePicture).padding(.horizontal, 14).padding(.top, 10)
            }
            transcript
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { paneHeight = $0 }
    }

    #if AIRC_TESTING
    static let testScrollToTop = Notification.Name("AircAgentPaneTestScrollToTop")
    #endif
    /// The conversation's height under which the live card hides its picture by itself (the picture is ~200 pt of it).
    static let roomForLivePicture: CGFloat = 560
    @State private var paneHeight: CGFloat = 1000
    /// agentpolish (agentuxreview #9): the transcript follows the latest step only while the person is at its bottom;
    /// scrolling up stops it, and the Latest pill (or scrolling back down) starts it again.
    @State private var follow = true
    @State private var scrollFrame: PaneScrollFrame?
    @State private var viewport: CGFloat = 0
    /// Something new came in while the person was reading further up.
    @State private var missed = false

    private func toBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        guard follow else { missed = true; return }
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.92)) { proxy.scrollTo("bottom", anchor: .bottom) }
        } else {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    /// The person scrolled (the content's top moved down while its height stayed): up stops following, the bottom
    /// starts it again. A fold or a new step changes the height, so it never counts as the person's scroll.
    private func scrolled(_ f: PaneScrollFrame) {
        defer { scrollFrame = f }
        let atBottom = f.maxY <= viewport + 28
        if atBottom {
            if !follow { follow = true }
            if missed { missed = false }
            return
        }
        guard let last = scrollFrame, abs(f.height - last.height) < 1 else { return }
        if f.minY > last.minY + 2, follow { follow = false }
    }

    /// The Latest pill: what's new below (the running step, else the answer).
    private var latestCaption: String {
        if run.approval != nil { return "Waiting for your OK" }
        if run.state.isActive, let s = run.steps.last(where: { $0.kind == .action }) { return s.text }
        if run.steps.last?.kind == .final { return "Answer" }
        return "Latest"
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.items) { item in AgentPaneItemView(item: item, model: model).id(item.id) }
                    if !run.partial.isEmpty {
                        Text(run.partial).aircFont(AircFont.body).foregroundStyle(theme.surfaceText.color)
                            .fixedSize(horizontal: false, vertical: true).id("partial").testAnchor("agentpane.partial")
                    } else if run.state == .running, !model.lastItemIsSteps {
                        AgentPaneThinking().id("thinking")
                    }
                    // agentflow: sent while it works, not delivered yet.
                    ForEach(run.pendingNotes) { n in AgentPanePendingNote(note: n, model: model).id("pending-\(n.id)") }
                    // Why the run ended, once, after its last step and next to the composer (nosteplimit: it was a
                    // red banner at the top, a gap, and the same line again at the bottom).
                    // A plan limit's Try again comes back by itself at its reset time.
                    if model.problem != nil {
                        TimelineView(.periodic(from: .now, by: 30)) { ctx in
                            if let p = model.problem(now: ctx.date) { problem(p) }
                        }.id("problem")
                    }
                    if !run.state.isActive, run.steps.contains(where: { $0.kind == .final }) { footerActions.id("footer") }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(GeometryReader { g in
                    Color.clear.preference(key: PaneScrollFrame.Key.self, value: PaneScrollFrame(g.frame(in: .named(PaneScrollFrame.space))))
                })
            }
            .coordinateSpace(name: PaneScrollFrame.space)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { viewport = $0 }
            .onPreferenceChange(PaneScrollFrame.Key.self) { if let f = $0 { scrolled(f) } }
            // Chat-like: a short transcript sits on the composer, so the banner is right under the last step and above
            // the field (nosteplimit).
            .defaultScrollAnchor(.bottom)
            .onChange(of: run.steps.count) { _, _ in
                // The person's own message: back to the bottom, whatever they were reading.
                if run.steps.last?.kind == .user { follow = true; missed = false }
                toBottom(proxy, animated: true)
            }
            // agentflow's pending message is the person's own too: back to the bottom.
            .onChange(of: run.pendingNotes.count) { _, _ in follow = true; missed = false; toBottom(proxy, animated: true) }
            .onChange(of: run.partial.count / 80) { _, _ in toBottom(proxy, animated: false) }
            .onChange(of: run.state) { _, _ in toBottom(proxy, animated: true) }
            .onChange(of: run.approval) { _, a in if a != nil { toBottom(proxy, animated: true) } }
            .overlay(alignment: .bottom) {
                if !follow, missed || run.state.isActive {
                    Button {
                        follow = true
                        missed = false
                        toBottom(proxy, animated: true)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down").font(.system(size: 9.5, weight: .bold))
                            Text(latestCaption).aircFont(AircFont.caption).lineLimit(1).truncationMode(.tail)
                        }
                        .foregroundStyle(theme.surfaceText.color)
                        .padding(.horizontal, 10).frame(height: 26).frame(maxWidth: 240)
                        .background(Capsule(style: .continuous).fill(.regularMaterial))
                        .overlay(Capsule(style: .continuous).strokeBorder(theme.surfaceBorder.color))
                        .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .help("Go to the latest step")
                    .testAnchor("agentpane.latest")
                }
            }
            .animation(.easeOut(duration: 0.18), value: follow)
            #if AIRC_TESTING
            // Checks: the person scrolls to the top (where a wheel posted to the app doesn't reach the pane).
            .onReceive(NotificationCenter.default.publisher(for: Self.testScrollToTop)) { _ in
                if let first = model.items.first { proxy.scrollTo(first.id, anchor: .top) }
            }
            #endif
        }
        .frame(maxHeight: .infinity)
        .onChange(of: model.run.taskID) { _, _ in follow = true; missed = false; scrollFrame = nil }
    }

    private func problem(_ p: AgentPaneModel.Problem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: p.isError ? "exclamationmark.circle.fill" : "pause.circle")
                    .font(.system(size: 12)).foregroundStyle(p.isError ? Color.red : theme.surfaceTextSecondary.color)
                Text(p.message).aircFont(AircFont.body).fontWeight(p.isError ? .semibold : .regular).foregroundStyle(theme.surfaceText.color)
                    .fixedSize(horizontal: false, vertical: true).testAnchor("agentpane.error.text")
            }
            if let d = p.detail {
                Text(d).aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color).fixedSize(horizontal: false, vertical: true)
            }
            // The buttons wrap onto a second line rather than cut a label ("Use Claude Code ins…", agentuxreview #5).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    switchButton(p)
                    problemButtons(p)
                }
                VStack(alignment: .trailing, spacing: 6) {
                    switchButton(p)
                    HStack(spacing: 6) { Spacer(minLength: 0); problemButtons(p) }
                }
            }
        }
        .padding(12)
        // Calm, like the rest of the pane; red only for a real error.
        .background(RoundedRectangle(cornerRadius: 10).fill(p.isError ? Color.red.opacity(0.05) : theme.tileFill.color))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(p.isError ? Color.red.opacity(0.3) : Color.clear))
        .testAnchor("agentpane.error")
    }

    @ViewBuilder private func switchButton(_ p: AgentPaneModel.Problem) -> some View {
        if let other = p.switchTo {
            Button("Use \(other.name.replacingOccurrences(of: " API key", with: "")) instead") { model.switchProvider(other, retrying: true) }
                .buttonStyle(.airc(p.retry ? .secondary : .primary, size: .small)).fixedSize().testAnchor("agentpane.error.switch")
        }
    }

    @ViewBuilder private func problemButtons(_ p: AgentPaneModel.Problem) -> some View {
        if let k = model.signInNeeded {
            Button(k == .codex ? "Sign in with ChatGPT" : "Sign in…") { model.signInAfterFailure(k) }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.error.signin")
        } else if p.settings {
            Button("Open Settings") { model.providers.first?.setUp() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.error.settings")
        }
        if p.continues {
            Button("Continue") { run.continueRun() }.buttonStyle(.airc(.primary, size: .small)).testAnchor("agentpane.continue")
        }
        if p.retry {
            Button("Try again") { model.retry() }.buttonStyle(.airc(.primary, size: .small)).fixedSize().testAnchor("agentpane.error.retry")
        }
    }

    /// agentcopy (agentuxreview #4): the run ended needing the person ("Needs you · Sign in to Steepwell"): they do it on
    /// the page (in the main view), then Continue; the agent goes on in the same tab.
    private func needCard(_ n: AgentRunCenter.Need) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange)
                Text("Needs you · \(n.what)").aircFont(AircFont.body).fontWeight(.semibold).foregroundStyle(theme.surfaceText.color)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).testAnchor("agentpane.need.title")
            }
            Text(n.short == "Sign in" ? "Sign in on the page, then Continue. The agent goes on from there in the same tab."
                                      : "Do what the page asks, then Continue. The agent goes on from there in the same tab.")
                .aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Spacer()
                if AgentMainView.shared.entry(for: run) != nil {
                    Button("Take over") { model.takeOver() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.need.takeover")
                }
                Button("Continue") { model.continueAfterNeed() }.buttonStyle(.airc(.primary, size: .small)).testAnchor("agentpane.need.continue")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(theme.isDark ? 0.16 : 0.09)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.45)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Needs you: \(n.what)")
        .testAnchor("agentpane.need")
    }

    private var footerActions: some View {
        HStack(spacing: 6) {
            Button("Copy") { model.copyAnswer() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.copy")
            Spacer()
            Text(run.usageLine).aircFont(AircFont.caption).foregroundStyle(theme.surfaceTextTertiary.color).lineLimit(1)
        }
    }

    private func takenOverBanner(_ t: AgentPaneModel.TakenOver) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("You have the page.").aircFont(AircFont.body).fontWeight(.semibold).foregroundStyle(theme.surfaceText.color)
            Text("The agent is paused while you use “\(t.title)” in this window. Hand it back to let the agent go on from where you left it.")
                .aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Spacer()
                Button("Stop task") { model.stopTask() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.takenover.stop")
                Button("Hand back") { model.handBack() }.buttonStyle(.airc(.primary, size: .small)).testAnchor("agentpane.handback")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(theme.tileFill.color))
        .testAnchor("agentpane.takenover")
    }
}

// MARK: Transcript items

struct AgentPaneItemView: View {
    let item: AgentPaneItem
    @ObservedObject var model: AgentPaneModel
    @Environment(\.aircTheme) private var theme

    var body: some View {
        switch item {
        case .prompt(_, let text):
            HStack {
                Spacer(minLength: 40)
                Text(text).aircFont(AircFont.body).foregroundStyle(theme.surfaceText.color).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12).fill(theme.selectedFill.color))
            }
            .testAnchor("agentpane.prompt")
        case .text(_, let text, let final):
            AgentPaneMarkdown(text: text).testAnchor(final ? "agentpane.answer" : "agentpane.say")
        case .steps(let id, let rows, let running):
            AgentPaneStepGroup(id: id, rows: rows, running: running, model: model)
        case .summary(let id, let line, let rows):
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    if model.expanded.contains(id) { model.expanded.remove(id) } else { model.expanded.insert(id) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: model.expanded.contains(id) ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                        Text(line).aircFont(AircFont.callout)
                    }
                    .foregroundStyle(theme.surfaceTextSecondary.color)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(line + (model.expanded.contains(id) ? ", expanded" : ", collapsed"))
                .testAnchor("agentpane.summary")
                if model.expanded.contains(id) { AgentPaneStepRail(rows: rows, runningLast: false).padding(.leading, 2).testAnchor("agentpane.steps.expanded") }
            }
        case .note(_, let kind, let text, let detail):
            AgentPaneNote(kind: kind, text: text, detail: detail)
        case .memory(_, let step):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                AgentPaneNote(kind: .memory, text: step.text, detail: step.detail)
                Spacer(minLength: 4)
                if step.memoryLine != nil {
                    Button("Undo") { model.run.undoMemory(step.id) }.buttonStyle(.airc(.secondary, size: .small))
                        .testAnchor("agentpane.memory.undo")
                }
            }
        case .receipt(let id, let receipt, let url):
            AgentPaneReceiptCard(answerID: id, receipt: receipt, url: url, model: model)
        case .sites(_, let sites):
            AgentPaneFlow(spacing: 6) {
                ForEach(sites, id: \.self) { s in
                    Button { model.open(s) } label: {
                        HStack(spacing: 4) {
                            AgentPaneSiteIcon(host: s.host, size: 12)
                            Text(s.host).aircFont(AircFont.callout).lineLimit(1)
                        }
                        .foregroundStyle(theme.surfaceText.color)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(theme.tileFill.color))
                    }
                    .buttonStyle(.plain)
                    .help("Open \(s.host) in a new tab")
                    .testAnchor("agentpane.site.\(s.host)")
                }
            }
        }
    }
}

/// The transcript's content frame in the scroll view (agentpolish: who scrolled, and whether it's at the bottom).
struct PaneScrollFrame: Equatable {
    var minY: CGFloat
    var maxY: CGFloat
    var height: CGFloat { maxY - minY }
    init(_ r: CGRect) { minY = r.minY; maxY = r.maxY }
    static let space = "agentpane.transcript"
    struct Key: PreferenceKey {
        static let defaultValue: PaneScrollFrame? = nil
        static func reduce(value: inout PaneScrollFrame?, nextValue: () -> PaneScrollFrame?) { value = nextValue() ?? value }
    }
}

/// agentpolish (agentuxreview #9): a group of steps while the task runs. The running group shows its last
/// `AgentPaneStepGroup.shown` rows under "N earlier steps"; a group the agent has written past folds into one line
/// ("6 steps · Clicked ‘Compare’"), as a finished task's steps do. Either opens on a click.
struct AgentPaneStepGroup: View {
    let id: UUID
    let rows: [AgentPaneItem.StepRow]
    let running: Bool
    @ObservedObject var model: AgentPaneModel
    @Environment(\.aircTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Rows the running group shows; more fold under "N earlier steps".
    static let shown = 3
    /// A finished group of this many rows or fewer stays open (folding one row saves nothing).
    static let openUpTo = 2

    private var expanded: Bool { model.expanded.contains(id) }
    /// Steps in rows (a merged row counts its steps: "Read 3 pages").
    static func count(_ rows: ArraySlice<AgentPaneItem.StepRow>) -> Int { rows.reduce(0) { $0 + $1.count } }

    var body: some View {
        Group {
            if running {
                let hidden = rows.count > Self.shown + 1 && !expanded ? rows.count - Self.shown : 0
                VStack(alignment: .leading, spacing: 4) {
                    if rows.count > Self.shown + 1 {
                        toggle(expanded ? "Fewer steps" : "\(Self.count(rows.prefix(rows.count - Self.shown))) earlier steps", anchor: "agentpane.steps.earlier")
                    }
                    AgentPaneStepRail(rows: Array(rows.dropFirst(hidden)), runningLast: model.run.state == .running)
                }
                .testAnchor("agentpane.steps")
            } else if rows.count <= Self.openUpTo {
                AgentPaneStepRail(rows: rows, runningLast: false).testAnchor("agentpane.steps")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    toggle(foldedLine, anchor: "agentpane.steps.fold")
                    if expanded { AgentPaneStepRail(rows: rows, runningLast: false).padding(.leading, 2).testAnchor("agentpane.steps.expanded") }
                }
                .testAnchor("agentpane.steps.folded")
            }
        }
    }

    /// "6 steps · Clicked ‘Compare’": how many, and the last thing it did.
    private var foldedLine: String {
        let n = Self.count(rows[...])
        var last = rows.last?.caption ?? ""
        if last.hasSuffix("…") { last.removeLast() }
        return "\(n) step\(n == 1 ? "" : "s")" + (last.isEmpty ? "" : " · " + last)
    }

    private func toggle(_ line: String, anchor: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.88)) {
                if expanded { model.expanded.remove(id) } else { model.expanded.insert(id) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                Text(line).aircFont(AircFont.callout).lineLimit(1).truncationMode(.tail)
            }
            .foregroundStyle(theme.surfaceTextSecondary.color)
            .padding(.leading, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(line + (expanded ? ", expanded" : ", collapsed"))
        .testAnchor(anchor)
    }
}

/// agentpolish (agentuxreview, delight #1): "a receipt, not a paragraph". Above the answer of a task that did something
/// the person allowed (paid, sent, posted): what it did and where, the facts its answer names (order number, total,
/// date), the page it ended on, and Open page / Copy.
struct AgentPaneReceiptCard: View {
    let answerID: UUID
    let receipt: AgentReceipt
    let url: URL?
    @ObservedObject var model: AgentPaneModel
    @ObservedObject private var thumbs = AgentTaskThumbs.shared
    @Environment(\.aircTheme) private var theme

    /// The task's card picture (its last page), only on the latest run's receipt: an older run ended on another page.
    private var picture: AgentTaskThumbs.Shot? {
        _ = thumbs.revision
        guard model.run.steps.last(where: { $0.kind == .final })?.id == answerID,
              let task = AgentTaskRecorder.shared.recordID(model.run), let shot = thumbs.task(task) else { return nil }
        // Only a picture of the page it ended on (a copy taken a moment early showed the checkout under "Paid"); a
        // picture read back from disk has no address and isn't shown.
        guard let at = shot.url, let url, at.host == url.host, at.path == url.path else { return nil }
        return shot
    }

    private var host: String? { receipt.site ?? url?.host.map(AgentPaneTimeline.trimmed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let p = picture {
                Image(decorative: p.image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity).frame(height: 116, alignment: .top).clipped()
                    .overlay(alignment: .bottom) { Rectangle().fill(theme.surfaceBorder.color).frame(height: 1) }
                    .accessibilityHidden(true)
                    .testAnchor("agentpane.receipt.picture")
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.accent.color)
                    Text(receipt.done).aircFont(AircFont.body).fontWeight(.semibold).foregroundStyle(theme.surfaceText.color)
                    if let host {
                        HStack(spacing: 4) {
                            AgentPaneSiteIcon(host: host, size: 12)
                            Text(host).aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if !receipt.facts.isEmpty {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                        ForEach(receipt.facts, id: \.label) { f in
                            GridRow {
                                Text(f.label).aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextTertiary.color)
                                Text(f.value).aircFont(AircFont.callout).fontWeight(.medium).foregroundStyle(theme.surfaceText.color)
                                    .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                    .testAnchor("agentpane.receipt.facts")
                }
                HStack(spacing: 6) {
                    if let url {
                        Button("Open page") { model.openReceiptPage(url) }.buttonStyle(.airc(.secondary, size: .small))
                            .help("Show the page it ended on").testAnchor("agentpane.receipt.open")
                    }
                    Button("Copy") { model.copyReceipt(receipt) }.buttonStyle(.airc(.secondary, size: .small))
                        .help("Copy what it did and the details").testAnchor("agentpane.receipt.copy")
                    Spacer(minLength: 0)
                }
            }
            .padding(10)
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.tileFill.color))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.surfaceBorder.color))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(receipt.copyText.replacingOccurrences(of: "\n", with: ", "))
        .testAnchor("agentpane.receipt")
    }
}

/// One-line steps on a 1 pt rail, each with its site's icon; the running one shimmers.
struct AgentPaneStepRail: View {
    let rows: [AgentPaneItem.StepRow]
    let runningLast: Bool
    @Environment(\.aircTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { n, r in
                let running = runningLast && n == rows.count - 1
                HStack(alignment: .center, spacing: 8) {
                    ZStack {
                        Rectangle().fill(theme.separator.color).frame(width: 1)
                            .padding(.top, n == 0 ? 11 : 0).padding(.bottom, n == rows.count - 1 ? 11 : 0)
                        AgentPaneSiteIcon(host: r.host, size: 14).background(Circle().fill(theme.surface.color).frame(width: 18, height: 18))
                    }
                    .frame(width: 16)
                    VStack(alignment: .leading, spacing: 0) {
                        AgentPaneShimmerText(text: r.caption, on: running)
                        if let d = r.detail, !d.isEmpty {
                            Text(d).aircFont(AircFont.caption).foregroundStyle(Color.red.opacity(0.8)).lineLimit(2)
                        }
                    }
                }
                .frame(minHeight: 22)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Step: \(r.caption)")
            }
        }
    }
}

/// The step's caption; the running step shimmers (Reduce Motion: a static bullet instead).
struct AgentPaneShimmerText: View {
    let text: String
    let on: Bool
    @Environment(\.aircTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let base = Text(text).aircFont(AircFont.callout).lineLimit(1).truncationMode(.middle)
        if on && !reduceMotion {
            // The sweep runs on Core Animation (idlecpu): a SwiftUI repeatForever redrew the pane every frame while an
            // agent worked (the app's main thread at the display's rate); the render server now moves the band.
            base.foregroundStyle(theme.surfaceTextSecondary.color)
                .overlay(AgentPaneShimmerSweep(content: AnyView(base.foregroundStyle(theme.surfaceText.color.opacity(0.9)))))
                .testAnchor("agentpane.step.running")
        } else {
            base.foregroundStyle(on ? theme.surfaceText.color : theme.surfaceTextSecondary.color)
        }
    }
}

/// The bright copy of the text under a band-shaped gradient mask that slides across it, 1.4 s per sweep, linear, like
/// the earlier SwiftUI version (band half the width, from one band left of the text to half a width past it). The
/// copy is drawn once; Core Animation moves the mask, so the app does no work per frame.
struct AgentPaneShimmerSweep: NSViewRepresentable {
    let content: AnyView

    final class SweepView: NSView {
        let host: NSHostingView<AnyView>
        let band = CAGradientLayer()
        private var sweptWidth: CGFloat = -1
        init(_ content: AnyView) {
            host = NSHostingView(rootView: content)
            super.init(frame: .zero)
            wantsLayer = true
            addSubview(host)
            band.colors = [NSColor.clear.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            layer?.mask = band
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            host.frame = bounds
            sweep()
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            sweptWidth = -1
            sweep()
        }
        /// (Re)starts the sweep when the width changes or the animation went away (a window move drops it).
        func sweep() {
            let w = bounds.width
            guard w > 0, window != nil else { return }
            if w == sweptWidth, band.animation(forKey: "sweep") != nil { return }
            sweptWidth = w
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.frame = CGRect(x: -w, y: 0, width: w * 0.5, height: bounds.height)
            CATransaction.commit()
            let a = CABasicAnimation(keyPath: "position.x")
            a.fromValue = -0.75 * w
            a.toValue = 1.75 * w
            a.duration = 1.4
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            band.add(a, forKey: "sweep")
        }
        /// Whether the sweep runs (checks read it).
        var sweeping: Bool { band.animation(forKey: "sweep") != nil }
    }

    func makeNSView(context: Context) -> SweepView { SweepView(content) }
    func updateNSView(_ v: SweepView, context: Context) { v.host.rootView = content }
}

struct AgentPaneThinking: View {
    var body: some View { AgentPaneShimmerText(text: "Thinking…", on: true).testAnchor("agentpane.thinking") }
}

/// A site's icon from the agent's pages, else a globe.
struct AgentPaneSiteIcon: View {
    let host: String?
    let size: CGFloat
    @Environment(\.aircTheme) private var theme

    var body: some View {
        if let img = AgentPaneTimeline.icon(host) {
            Image(nsImage: img).resizable().interpolation(.high).frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            Image(systemName: "globe").font(.system(size: size * 0.8)).foregroundStyle(theme.surfaceTextTertiary.color).frame(width: size, height: size)
        }
    }
}

struct AgentPaneNote: View {
    let kind: AgentStep.Kind
    let text: String
    let detail: String?
    @Environment(\.aircTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: icon).font(.system(size: 11)).foregroundStyle(tint).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(text).aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color).fixedSize(horizontal: false, vertical: true)
                if let detail, !detail.isEmpty {
                    Text(detail).aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextTertiary.color).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .testAnchor(anchor)
    }

    private var icon: String {
        switch kind {
        case .warning: return "exclamationmark.triangle.fill"
        case .approval: return "hand.raised.fill"
        case .decision: return text.hasPrefix("Allowed") ? "checkmark.circle.fill" : "xmark.circle.fill"
        case .error: return "exclamationmark.circle.fill"
        case .memory: return "book.closed"
        default: return "info.circle"
        }
    }

    private var tint: Color {
        switch kind {
        case .warning, .approval: return .orange
        case .error: return .red
        default: return theme.surfaceTextTertiary.color
        }
    }

    private var anchor: String {
        switch kind {
        case .warning: return "agentpane.warning"
        case .decision: return "agentpane.decision"
        case .error: return "agentpane.errorline"
        default: return "agentpane.note"
        }
    }
}

/// The agent's text: Markdown (bold, lists, links, code) as AttributedString renders it.
struct AgentPaneMarkdown: View {
    let text: String
    @Environment(\.aircTheme) private var theme

    var body: some View {
        Text(Self.attributed(text)).aircFont(AircFont.body).foregroundStyle(theme.surfaceText.color).textSelection(.enabled)
            .tint(theme.accentText.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func attributed(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// Lays chips out in rows.
struct AgentPaneFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
        }
        return CGSize(width: width, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + spacing; line = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

// MARK: Providers

struct AgentPaneProviderRow: View {
    let provider: AgentPaneProvider
    @ObservedObject var model: AgentPaneModel
    @Environment(\.aircTheme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.title).aircFont(AircFont.body).fontWeight(.semibold).foregroundStyle(theme.surfaceText.color)
                Text("\(provider.subtitle) · \(provider.status)").aircFont(AircFont.caption).foregroundStyle(theme.surfaceTextSecondary.color).lineLimit(1)
                    .help(provider.hint ?? "")
            }
            Spacer(minLength: 6)
            if let fix = provider.fix {
                Button(fix) { provider.setUp(in: model) }.buttonStyle(.airc(provider.primary ? .primary : .secondary, size: .small)).testAnchor("agentpane.provider.\(provider.id).fix")
            } else {
                Button("Use") { model.switchProvider(provider, retrying: false) }.buttonStyle(.airc(provider.primary ? .primary : .secondary, size: .small))
                    .testAnchor("agentpane.provider.\(provider.id).use")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.surfaceBorder.color))
        .testAnchor("agentpane.provider.\(provider.id)")
    }
}

// MARK: Install and sign in

/// Claude Code / Codex not installed or signed out (design §8, M4): the command from its docs with Copy and "Open Terminal
/// with this command", then Use it; Sign in… with the CLI's own sign-in, and "Waiting for sign-in…" until it's done.
struct AgentPaneSetupCard: View {
    let setup: AgentPaneModel.Setup
    @ObservedObject var model: AgentPaneModel
    @Environment(\.aircTheme) private var theme
    @State private var copied = false

    private var name: String { setup.kind.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title).aircFont(AircFont.body).fontWeight(.semibold).foregroundStyle(theme.surfaceText.color)
                    .fixedSize(horizontal: false, vertical: true).testAnchor("agentpane.setup.title")
                Spacer(minLength: 4)
                Button { model.cancelSetup() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(theme.surfaceTextTertiary.color).help("Close").accessibilityLabel("Close")
                    .testAnchor("agentpane.setup.close")
            }
            Text(detail).aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color)
                .fixedSize(horizontal: false, vertical: true).testAnchor("agentpane.setup.detail")
            switch setup.step {
            case .install:
                command
                HStack(spacing: 6) {
                    Button("Docs") { model.openSetupDocs() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.setup.docs")
                    Spacer(minLength: 0)
                    Button("Check again") { model.recheckSetup() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.setup.check")
                    Button("Open in Terminal") { model.openSetupInTerminal() }.buttonStyle(.airc(.primary, size: .small))
                        .help("Opens Terminal with this command. It runs only when you press Return there.")
                        .testAnchor("agentpane.setup.terminal")
                }
            case .found:
                HStack { Spacer(); Button("Use it") { model.useSetup() }.buttonStyle(.airc(.primary, size: .small)).testAnchor("agentpane.setup.use") }
            case .signIn, .failed:
                HStack {
                    Spacer()
                    Button(setup.kind == .codex ? "Sign in with ChatGPT" : "Sign in…") { model.signIn() }.buttonStyle(.airc(.primary, size: .small)).testAnchor("agentpane.setup.signin")
                }
            case .waiting(let url):
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for sign-in…").aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color).testAnchor("agentpane.setup.waiting")
                    Spacer(minLength: 0)
                    if url != nil {
                        Button("Open page again") { model.reopenSignInPage() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.setup.reopen")
                    }
                    Button("Cancel") { model.cancelSetup() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.setup.cancel")
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(theme.tileFill.color))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.surfaceBorder.color))
        .accessibilityElement(children: .contain)
        .testAnchor("agentpane.setup")
    }

    private var title: String {
        switch setup.step {
        case .install: return "Install \(name)"
        case .found: return "\(name) is on this Mac"
        case .signIn: return setup.kind == .codex ? "Sign in with ChatGPT" : "Sign in to \(name)"
        case .waiting: return "Signing in to \(name)"
        case .failed: return "\(name) isn't signed in"
        }
    }

    private var detail: String {
        switch setup.step {
        case .install:
            return "Run this in Terminal (from \(setup.kind.install.docs.host ?? "its docs")). Airc checks again when you come back."
        case .found:
            let v = AgentCLIDetector.shared.status(setup.kind).map { $0.summary(setup.kind) } ?? name
            return "Found: \(v)."
        case .signIn:
            return setup.kind == .claudeCode
                ? "Claude Code signs in with its own sign-in in Terminal. Airc never sees your password or token."
                : "Use your ChatGPT subscription: Codex opens ChatGPT's own sign-in page in a tab. Airc never sees your password or token."
        case .waiting(let url):
            return url == nil ? "Finish signing in in Terminal. Your task goes on by itself." : "Finish signing in in the tab that opened. Your task goes on by itself."
        case .failed(let why):
            return why
        }
    }

    private var command: some View {
        HStack(spacing: 6) {
            Text(setup.kind.install.command).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(theme.surfaceText.color)
                .textSelection(.enabled).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .testAnchor("agentpane.setup.command")
            Spacer(minLength: 4)
            Button(copied ? "Copied" : "Copy") {
                model.copySetupCommand()
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            }
            .buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.setup.copy")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(theme.fieldFill.color))
    }
}

/// An Anthropic or OpenAI API key, pasted in the pane: kept in the Mac's Keychain, sent only to that provider.
struct AgentPaneKeyCard: View {
    let provider: AgentProvider
    @ObservedObject var model: AgentPaneModel
    @Environment(\.aircTheme) private var theme
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Add your \(provider.name) API key").aircFont(AircFont.body).fontWeight(.semibold).foregroundStyle(theme.surfaceText.color)
                    .testAnchor("agentpane.key.title")
                Spacer(minLength: 4)
                Button { model.cancelSetup() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(theme.surfaceTextTertiary.color).help("Close").accessibilityLabel("Close")
                    .testAnchor("agentpane.key.close")
            }
            Text("It stays in your Mac's Keychain and goes only to \(provider.name). Use is billed to your key.")
                .aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color).fixedSize(horizontal: false, vertical: true)
            SecureField(provider == .anthropic ? "sk-ant-…" : "sk-…", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7).fill(theme.fieldFill.color))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(focused ? theme.focusRing.color.opacity(0.6) : theme.surfaceBorder.color))
                .focused($focused)
                .onSubmit { model.saveKey(draft) }
                .accessibilityLabel("\(provider.name) API key")
                .testAnchor("agentpane.key.field")
            if let e = model.keyError {
                Text(e).aircFont(AircFont.caption).foregroundStyle(Color.red).testAnchor("agentpane.key.error")
            }
            HStack(spacing: 6) {
                Button("Get a key") { model.openKeyPage() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentpane.key.get")
                Spacer(minLength: 0)
                Button("Save") { model.saveKey(draft) }.buttonStyle(.airc(.primary, size: .small))
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    .testAnchor("agentpane.key.save")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(theme.tileFill.color))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.surfaceBorder.color))
        .onAppear { DispatchQueue.main.async { focused = true } }
        .testAnchor("agentpane.key")
    }
}

// MARK: Approval

/// Pay, send, post, delete: pinned above the composer. Nothing is pre-selected; Esc denies.
struct AgentPaneApproval: View {
    let run: AgentRunCenter
    let request: AgentApprovalRequest
    /// The keys are here (a "needs you" click landed on it): Allow once is the default button, Return presses it.
    var focused = false
    @Environment(\.aircTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text(request.title).aircFont(AircFont.body).fontWeight(.semibold).foregroundStyle(theme.surfaceText.color)
            }
            // agentreplay: a picture of exactly what Airc will press, outlined (taken just before asking).
            if let crop = request.crop { AgentApprovalCrop(crop: crop, anchor: "agentpane.approval").padding(.vertical, 2) }
            // agentcopy (agentuxreview #6): what will happen, in Airc's voice, and what the page says it costs; never
            // the word the gate matched.
            Text(request.sentence).aircFont(AircFont.callout).foregroundStyle(theme.surfaceTextSecondary.color)
                .fixedSize(horizontal: false, vertical: true).testAnchor("agentpane.approval.sentence")
            if let sum = request.summary {
                Text(sum).aircFont(AircFont.callout).fontWeight(.medium).foregroundStyle(theme.surfaceText.color)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true).testAnchor("agentpane.approval.summary")
            }
            HStack(spacing: 6) {
                Text(focused ? "Return allows once · Esc denies" : "Esc denies").aircFont(AircFont.caption).foregroundStyle(theme.surfaceTextTertiary.color)
                    .testAnchor("agentpane.approval.keys")
                Spacer()
                Button("Deny") { run.answerApproval(allow: false) }.buttonStyle(.airc(.secondary, size: .small))
                    .testAnchor("agentpane.deny")
                Button("Allow once") { run.answerApproval(allow: true) }.buttonStyle(.airc(focused ? .primary : .secondary, size: .small))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.focusRing.color.opacity(focused ? 0.8 : 0), lineWidth: 2).padding(-3))
                    .testAnchor("agentpane.allow")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(theme.isDark ? 0.16 : 0.09)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.45)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Waiting for your OK: \(request.title) \(request.sentence) \(request.summary ?? "")")
        .onAppear { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                         userInfo: [.announcement: "Airc Agent needs your OK: \(request.title)", .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
        .testAnchor("agentpane.approval")
    }
}

// MARK: Send at the next step

/// A message sent while the agent works (agentflow): the prompt's bubble, dimmed, with "Sends at the next step", ✎ (back
/// into the field) and ✕ (removed), until the agent gets it.
struct AgentPanePendingNote: View {
    let note: AgentRunCenter.PendingNote
    @ObservedObject var model: AgentPaneModel
    @Environment(\.aircTheme) private var theme

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack {
                Spacer(minLength: 40)
                Button { model.editNote(note.id) } label: {
                    Text(note.text).aircFont(AircFont.body).foregroundStyle(theme.surfaceText.color.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.surfaceBorder.color, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                        .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .help("Edit")
                .testAnchor("agentpane.pending.text")
            }
            HStack(spacing: 8) {
                Image(systemName: "clock").font(.system(size: 9))
                Text(model.run.isBusy ? "Sends at the next step" : "Sends with your next message").aircFont(AircFont.caption)
                Button { model.editNote(note.id) } label: { Image(systemName: "pencil").font(.system(size: 10, weight: .medium)) }
                    .buttonStyle(.plain).help("Edit").accessibilityLabel("Edit").testAnchor("agentpane.pending.edit")
                Button { model.removeNote(note.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(.plain).help("Don't send").accessibilityLabel("Don't send").testAnchor("agentpane.pending.remove")
            }
            .foregroundStyle(theme.surfaceTextTertiary.color)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Not sent yet: \(note.text)")
        .testAnchor("agentpane.pending")
    }
}

// MARK: Composer

struct AgentPaneComposer: View {
    @ObservedObject var model: AgentPaneModel
    private var run: AgentRunCenter { model.run }
    @Environment(\.aircTheme) private var theme
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                if let p = model.page, run.steps.isEmpty { chip(p) }
                TextField(model.placeholder, text: $model.text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .aircFont(AircFont.body)
                    .lineLimit(2...8)
                    .focused($focused)
                    .onSubmit { model.send() }
                    // agentflow: ⌘↩ interrupts and sends now (↩ waits for the next step).
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command), !press.modifiers.contains(.shift) else { return .ignored }
                        model.sendNow()
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard model.text.isEmpty else { return .ignored }
                        model.recall()
                        return .handled
                    }
                    .testAnchor("agentpane.field")
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(theme.fieldFill.color))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focused ? theme.focusRing.color.opacity(0.6) : theme.surfaceBorder.color))
            HStack(spacing: 6) {
                providerPill
                levelPill
                Spacer(minLength: 4)
                if let p = model.progress {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(model.progress ?? p).aircFont(AircFont.caption).foregroundStyle(theme.surfaceTextTertiary.color).monospacedDigit()
                    }
                    .testAnchor("agentpane.progress")
                }
                sendButton
            }
            if let h = model.sendHint, !model.armedStop {
                Text(h).aircFont(AircFont.caption).foregroundStyle(theme.surfaceTextTertiary.color).testAnchor("agentpane.sendhint")
            }
            if model.armedStop {
                Text("Press Esc again to stop").aircFont(AircFont.caption).foregroundStyle(theme.surfaceTextTertiary.color)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 4)
    }

    private func chip(_ p: AgentPaneModel.PageChip) -> some View {
        HStack(spacing: 4) {
            AgentPaneSiteIcon(host: p.url.host, size: 12)
            Text("\(p.title) · \(p.url.host.map(AgentPaneTimeline.trimmed) ?? "")").aircFont(AircFont.caption).lineLimit(1).truncationMode(.middle)
            Button { model.removeChip() } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                .buttonStyle(.plain).help("Don't attach this page").testAnchor("agentpane.chip.remove")
        }
        .foregroundStyle(theme.surfaceTextSecondary.color)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(theme.tileFill.color))
        .frame(maxWidth: 300, alignment: .leading)
        .testAnchor("agentpane.chip")
    }

    private var providerPill: some View {
        Menu {
            Section("On this Mac") {
                ForEach(model.providers.filter { $0.group == .plan }) { p in
                    Button {
                        if p.ready { model.switchProvider(p, retrying: false) } else { p.setUp(in: model) }
                    } label: {
                        Text(p.selected ? "✓ \(p.title)" : p.title) + Text(p.ready ? "  \(p.subtitle)" : "  \(p.fix ?? "")")
                    }
                }
            }
            Section("API keys") {
                ForEach(model.providers.filter { $0.group == .key }) { p in
                    Button {
                        if p.ready { model.switchProvider(p, retrying: false) } else { p.setUp(in: model) }
                    } label: {
                        Text(p.selected ? "✓ \(p.name)" : p.name) + Text(p.ready ? "  \(p.status)" : "  \(p.fix ?? "")")
                    }
                }
            }
            Divider()
            Button("Manage in Settings…") { (NSApp.delegate as? AppDelegate)?.showSettings(page: .ai) }
        } label: {
            Text(model.providerLabel).aircFont(AircFont.caption).lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().strokeBorder(theme.surfaceBorder.color))
        .disabled(run.state.isActive)
        .help("Who runs the agent")
        .testAnchor("agentpane.provider")
    }

    private var levelPill: some View {
        Menu {
            ForEach(AgentLevel.allCases, id: \.self) { l in
                Button(l == run.level ? "✓ \(l.name)" : l.name) { run.level = l }
            }
        } label: {
            Text(run.level.name).aircFont(AircFont.caption)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().strokeBorder(theme.surfaceBorder.color))
        .disabled(run.state.isActive)
        .help(AgentLevel.help)
        .testAnchor("agentpane.level")
    }

    @ViewBuilder private var sendButton: some View {
        if run.state.isActive && run.approval == nil {
            // agentflow: with text in the field, ↑ sends it at the next step (■ stays for Stop).
            if !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { arrowButton(help: "Send at the next step (↩)") }
            Button { model.stop() } label: {
                // The glyph in the surface colour on a text-coloured circle: dark on light, light on dark (onAccent was white on
                // white in dark Spaces).
                Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(theme.surface.color)
                    .frame(width: 28, height: 28).background(Circle().fill(theme.surfaceText.color))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(".", modifiers: .command)
            .help("Stop (⌘.)")
            .accessibilityLabel("Stop")
            .testAnchor("agentpane.stop")
        } else {
            arrowButton(help: "Send (↩)")
        }
    }

    private func arrowButton(help: String) -> some View {
        let empty = model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button { model.send() } label: {
            Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(theme.onAccent.color)
                .frame(width: 28, height: 28).background(Circle().fill(theme.accent.color.opacity(empty ? 0.4 : 1)))
        }
        .buttonStyle(.plain)
        .disabled(empty)
        .help(help)
        .accessibilityLabel("Send")
        .testAnchor("agentpane.send")
    }
}
