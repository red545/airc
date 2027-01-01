// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircKit

extension WindowController {
    /// Neither a closing Watch, a notification landing nor the pane composer
    /// should reclaim the keyboard from the page the person just requested.
    func focusTakenPage(_ page: EngineTab) {
        guard let id = shownTabID, engineTab(for: id) === page else { return }
        AgentAttention.LandingFocus.supersede()
        AgentPaneController.pane(of: self)?.endFocusKeep()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(page.view)
        page.focus()
    }

    enum AgentTabAction: String {
        case give = "Give to Agent"
        case release = "Release to Me"
    }

    func agentTabAction(_ id: String) -> AgentTabAction? {
        guard app?.store === store, let t = store.tab(id) else { return nil }
        let main = AgentMainView.shared
        if main.canRelease(id, in: self) { return .release }
        // A Favorite has no Space of its own. Its task still belongs to the Space it was given in.
        guard !main.isHosted(id), t.spaceID == nil || t.spaceID == currentSpaceID,
              store.space(currentSpaceID)?.profileID == t.profileID,
              store.split(containing: id) == nil,
              AgentMainView.canGive(engineTab(for: id)?.url ?? URL(string: t.url)) else { return nil }
        return .give
    }

    func addAgentTabAction(to menu: NSMenu, id: String) {
        guard let action = agentTabAction(id) else { return }
        menu.add(action.rawValue) { [weak self] in self?.performHandoff(action, id: id) }
    }

    private func performHandoff(_ action: AgentTabAction, id: String) {
        guard agentTabAction(id) == action else { return }
        switch action {
        case .give: AgentMainView.shared.give(id, in: self)
        case .release: AgentMainView.shared.release(id, in: self)
        }
    }

    func agentHandoffCommand() -> CommandAction? {
        if let watch = sidebar.agents.watch, AgentActivity.shared.model.row(watch.rowID)?.isLive == true {
            return .init(title: AgentTabAction.release.rawValue, symbol: "hand.raised", hint: "",
                         keywords: ["release tab", "take back", "agent tab"]) { [weak watch] in watch?.releaseTab() }
        }
        guard let id = shownTabID, let action = agentTabAction(id) else { return nil }
        return .init(title: action.rawValue, symbol: action == .give ? "sparkles" : "hand.raised", hint: "",
                     keywords: action == .give ? ["give tab to agent", "hand to agent"] : ["release tab", "take back", "agent tab"]) { [weak self] in
            guard let self, self.shownTabID == id else { return }
            self.performHandoff(action, id: id)
        }
    }
}

extension SidebarAgentsView {
    func releaseTab(_ rowID: String) {
        guard let row = AgentActivity.shared.model.row(rowID), row.isLive,
              let w = AgentCenter.shared.windows[row.window], let page = w.tab(row.tab) else { return }
        if watch?.rowID == rowID { closeWatch() }
        let main = AgentMainView.shared
        if let entry = main.entry(page), let owner = entry.controller {
            main.release(entry.tabID, in: owner)
        } else if let c = controller {
            // An outside app has no Today row. Use its normal move and loss-of-control notification.
            if let why = AgentCenter.shared.takeOver(window: row.window, tab: row.tab, into: c) {
                c.showToast(why)
            } else {
                AgentPrompts.shared.cancelForRelease(page)
                AgentNeedsYou.withdraw(rowID: rowID)
            }
        }
    }
}
