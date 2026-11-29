// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit
import SwiftUI

/// A page attached to the next prompt (the Command Bar's Ask mode, the task view's composer): read once at send time as
/// the pane does, by its title and address.
struct AgentAskContext: Equatable, Identifiable {
    let tabID: String
    let title: String
    let url: URL
    var id: String { tabID }
    var host: String { url.host.map(AgentPaneTimeline.trimmed) ?? url.absoluteString }

    /// The prompt's tail that tells the agent which page the person means (the pane's own line, so the task title and
    /// the bubble leave it out).
    static func promptLine(_ pages: [AgentAskContext]) -> String {
        guard !pages.isEmpty else { return "" }
        return AgentPaneItem.pageLine + pages.map { "“\($0.title)” — \($0.url.absoluteString)" }.joined(separator: "; ")
    }

    /// The window's shown page, when it's a web page.
    static func shownPage(of c: WindowController) -> AgentAskContext? {
        guard let id = c.shownTabID else { return nil }
        return tab(id, in: c)
    }

    static func tab(_ id: String, in c: WindowController) -> AgentAskContext? {
        guard let tab = c.store.tab(id), let url = URL(string: tab.url), ["http", "https", "file"].contains(url.scheme ?? "") else { return nil }
        return AgentAskContext(tabID: id, title: tab.title.isEmpty ? (url.host ?? url.absoluteString) : tab.title, url: url)
    }

    /// This Space's web tabs for the + menu, most recent first (at most 12).
    static func spaceTabs(of c: WindowController) -> [AgentAskContext] {
        let tabs = c.store.state.tabs.values.filter { $0.spaceID == c.currentSpaceID }
            .sorted { $0.lastActiveAt > $1.lastActiveAt }
        return tabs.prefix(24).compactMap { tab($0.id, in: c) }.prefix(12).map { $0 }
    }
}

/// The chips under an Ask field (asidepass; docs/user/agents.md, "Ask from the Command Bar"): + attaches a tab, then
/// where the task runs (this Mac, in the Space's profile), what it asks you first (Airc's approval rule), and on the
/// right who runs it and how long it may go on. The same row sits under the task view's composer.
struct AgentAskChips: View {
    @Binding var attached: [AgentAskContext]
    /// The tabs + offers (this Space's, shown page first).
    let tabs: () -> [AgentAskContext]
    let profileName: String
    var disabled = false
    var compact = false
    /// agentparallel: the chips set up the next task; tasks already running never lock them.
    private var level: AgentLevel { _ = settings.providers; return AgentModelSettings.shared.values.level }
    @ObservedObject private var settings = AgentAskChipsModel.shared
    @Environment(\.aircTheme) private var theme

    var body: some View {
        HStack(spacing: compact ? 4 : 6) {
            attach
            ForEach(attached) { a in attachedChip(a) }
            // agentpolish (agentuxreview #13): where it runs and what it asks first are facts, not choices: plain labels
            // (no chevron, nothing to open), with the details in their tooltips. Only who runs it and how long it
            // thinks are menus.
            label(symbol: "laptopcomputer", text: compact ? nil : "This Mac", anchor: "agentask.where",
                  help: "Runs on this Mac in your “\(profileName)” profile, in a tab of this window")
            label(symbol: "checkmark.shield", text: compact ? nil : "Asks first", anchor: "agentask.safety",
                  help: "Airc asks you before the agent pays, sends, posts or deletes anything. It never sees your passwords: saved logins fill in by name.")
            Spacer(minLength: 6)
            providerMenu
            levelMenu
        }
        .disabled(disabled)
        .testAnchor("agentask.chips")
    }

    private var attach: some View {
        Menu {
            let list = tabs()
            if list.isEmpty { Text("No pages in this Space") }
            ForEach(list) { t in
                Button {
                    if !attached.contains(t) { attached.append(t) }
                } label: { Text(t.title) + Text("  \(t.host)") }
                .disabled(attached.contains(t))
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(theme.surfaceTextSecondary.color)
        .background(Circle().fill(theme.tileFill.color.opacity(0.0001)))
        .help("Attach a tab (or type @)")
        .accessibilityLabel("Attach a tab")
        .testAnchor("agentask.attach")
    }

    private func attachedChip(_ a: AgentAskContext) -> some View {
        HStack(spacing: 4) {
            AgentPaneSiteIcon(host: a.url.host, size: 12)
            Text(a.title).aircFont(AircFont.caption).lineLimit(1).truncationMode(.tail).frame(maxWidth: 150, alignment: .leading)
            Button { attached.removeAll { $0 == a } } label: { Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold)) }
                .buttonStyle(.plain).help("Don't attach this page").accessibilityLabel("Remove \(a.title)")
                .testAnchor("agentask.attached.remove")
        }
        .foregroundStyle(theme.surfaceText.color)
        .padding(.leading, 6).padding(.trailing, 7).padding(.vertical, 3)
        .background(Capsule().fill(theme.tileFill.color))
        .overlay(Capsule().strokeBorder(theme.surfaceBorder.color))
        .testAnchor("agentask.attached")
    }

    private func label(symbol: String, text: String?, anchor: String, help: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10.5, weight: .medium))
            if let text { Text(text).aircFont(AircFont.caption) }
        }
        .fixedSize()
        .foregroundStyle(theme.surfaceTextTertiary.color)
        .padding(.horizontal, 4).padding(.vertical, 3)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
        .testAnchor(anchor)
    }

    private var providerMenu: some View {
        let providers = settings.providers
        return Menu {
            Section("On this Mac") {
                ForEach(providers.filter { $0.group == .plan }) { p in
                    Button { pick(p) } label: { Text(p.selected ? "✓ \(p.title)" : p.title) + Text(p.ready ? "  \(p.subtitle)" : "  \(p.fix ?? "")") }
                }
            }
            Section("API keys") {
                ForEach(providers.filter { $0.group == .key }) { p in
                    Button { pick(p) } label: { Text(p.selected ? "✓ \(p.name)" : p.name) + Text(p.ready ? "  \(p.status)" : "  \(p.fix ?? "")") }
                }
            }
            // agentpolish (agentuxreview #13): the model, a real choice for an API key; the person's own CLI uses its
            // own model.
            if let p = providers.first(where: \.selected) {
                if let cli = p.cli {
                    Section("Model") { Text("\(cli.name) uses its own model") }
                } else {
                    Section("Model") {
                        let current = AgentModelSettings.shared.model
                        ForEach(AgentModel.all.filter { $0.provider == current.provider }) { m in
                            Button(m.id == current.id ? "✓ \(m.name)" : m.name) { Self.choose(m); settings.changed() }
                        }
                    }
                }
            }
            Divider()
            Button("Manage in Settings…") { (NSApp.delegate as? AppDelegate)?.showSettings(page: .ai) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "sparkle").font(.system(size: 10, weight: .medium))
                Text(settings.providerLabel).aircFont(AircFont.caption).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.6)
            }
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(theme.surfaceTextTertiary.color)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .help("Who runs the agent")
        .testAnchor("agentask.provider")
    }

    private var levelMenu: some View {
        Menu {
            ForEach(AgentLevel.allCases, id: \.self) { l in
                Button(l == level ? "✓ \(l.name)" : l.name) {
                    AgentModelSettings.shared.update { $0.level = l }
                    for r in AgentTaskCenter.shared.runs where !r.isBusy { r.level = l }
                }
            }
            Divider()
            Text(AgentLevel.help)
        } label: {
            HStack(spacing: 3) {
                Text(level.name).aircFont(AircFont.caption)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.6)
            }
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(theme.surfaceTextTertiary.color)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .help(AgentLevel.help)
        .testAnchor("agentask.level")
    }

    /// Makes `m` the model its provider's key uses.
    static func choose(_ m: AgentModel) {
        AgentModelSettings.shared.update { v in
            if m.provider == .anthropic { v.anthropicModel = m.id } else { v.openaiModel = m.id }
        }
    }

    private func pick(_ p: AgentPaneProvider) {
        if p.ready { p.choose(); settings.changed() } else { p.setUp() }
    }
}

/// The provider list and label for the chips, refreshed when settings or the CLI detector change (never per keystroke).
final class AgentAskChipsModel: ObservableObject {
    static let shared = AgentAskChipsModel()
    @Published private(set) var providers: [AgentPaneProvider] = []
    private var observers: [NSObjectProtocol] = []

    private init() {
        for n in [AgentModelSettings.changed, AgentCLIDetector.changed] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.changed() })
        }
        changed()
    }

    func changed() { providers = AgentPaneProvider.all() }

    /// "Codex", "Claude Code", "Anthropic · Claude Opus 5.5", or "Connect your AI".
    var providerLabel: String {
        guard let p = providers.first(where: \.selected) else { return "Connect your AI" }
        if p.cli != nil { return p.name }
        return p.name.replacingOccurrences(of: " API key", with: "") + " · " + AgentModelSettings.shared.model.name
    }

    var connected: Bool { AgentRunCenter.hasKey }
}
