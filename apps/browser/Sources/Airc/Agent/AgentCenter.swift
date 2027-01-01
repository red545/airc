// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircKit

/// Agents in Airc (docs/user/agents.md): AI apps such as Claude use Airc through its MCP connector. On by default
/// (Settings › Agents › "Let AI apps use Airc"). When on:
/// - a 0600 socket in the data folder takes MCP clients through the bundled `airc-mcp` helper (Contents/Helpers);
/// - the first connection from an app Airc hasn't seen asks once: "Allow ‘Claude’ to use Airc?" (AgentApproval.swift),
///   and the answer is kept per app, identified by its code signature (AgentClientIdentity.swift);
/// - each connection uses one profile, any normal profile the person hasn't switched off, with its logins and cookies;
///   private windows are never reachable (agent tools only see agent windows);
/// - its pages live in agent windows that never take focus and aren't on screen;
/// - no tool returns saved passwords, passkeys, cookies or Keychain items: saved logins only fill (fill_saved_login);
/// - every call is logged without content (AgentLog.jsonl), the Dock icon wears ✦ while an agent is connected, and
///   Dock menu › Stop Agents closes every connection and agent window.
///
/// Launch options: `--agent-headless` brings up the engine and the server with no browser window. Test builds also take
/// `--agent-server` (on for this run), `--agent-grant=<profile>` (only these profiles for this run), `--agent-http` (the
/// loopback transport), `--agent-approve=allow|deny` (answer approvals without asking) and `--agent-quit-after=<s>`.
final class AgentCenter {
    static let shared = AgentCenter()
    /// Posted on the main thread whenever what Settings › Agents shows changes.
    static let changed = Notification.Name("AircAgentsChanged")

    struct Settings: Codable {
        var enabled = true
        /// Profiles the person switched off (all normal profiles are open to agents by default).
        var blockedProfiles: [String] = []
        /// Apps the person answered, by identity key.
        var clients: [AgentClient] = []
        /// Settings › Agents › "Show agent pages in front": each agent page shows live in the profile's window as it
        /// opens (Watch, in the Agents folder) instead of only off screen. Off by default.
        var showInFront = false
        /// Settings › Agents › Other devices: "Allow other devices on your Tailscale network" (AgentRemote.swift). Off
        /// by default; it needs agents on too.
        var remoteEnabled = false
        /// The port it listens on (the same every launch, so a paired device's URL keeps working).
        var remotePort: Int?
        /// Settings › Agents › "Keep finished agents for": minutes a finished agent stays in the Agents folder (1, 5, 30);
        /// 0 until the person clears it. 5 by default.
        var keepFinishedMinutes = 5
        /// Settings › Agents › "Files agents may upload": a folder whose files upload_file may use (nil: only the
        /// app's own Airc folder).
        var uploadFolder: String?
        var keepFinished: TimeInterval? { keepFinishedMinutes > 0 ? TimeInterval(keepFinishedMinutes) * 60 : nil }

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
            blockedProfiles = try c.decodeIfPresent([String].self, forKey: .blockedProfiles) ?? []
            clients = try c.decodeIfPresent([AgentClient].self, forKey: .clients) ?? []
            showInFront = try c.decodeIfPresent(Bool.self, forKey: .showInFront) ?? false
            remoteEnabled = try c.decodeIfPresent(Bool.self, forKey: .remoteEnabled) ?? false
            remotePort = try c.decodeIfPresent(Int.self, forKey: .remotePort)
            keepFinishedMinutes = try c.decodeIfPresent(Int.self, forKey: .keepFinishedMinutes) ?? 5
            uploadFolder = try c.decodeIfPresent(String.self, forKey: .uploadFolder)
        }
    }

    weak var app: AppDelegate?
    private(set) var settings = Settings()
    /// Downloads agents' pages started (AgentFiles.swift), by profile/engine id, and each agent tab's last input.
    var agentDownloads: [String: AgentDownload] = [:]
    var lastAgentAction: [ObjectIdentifier: Date] = [:]
    private var runEnabled = false
    private var runGrants: [String] = []      // test builds: names or IDs from --agent-grant
    private var runHTTP = false
    private(set) var headless = false
    private var server: AgentServer?
    /// Other devices on the Tailscale network (AgentRemote.swift), while that's on.
    private(set) var remote: RemoteAgentListener?
    /// The paired devices: Airc's Keychain item (memory only in scripted runs, never the account's Keychain).
    private(set) lazy var remoteStore = RemoteDeviceStore(keychain: !(app?.options.isAutomated ?? true))
    private var runRemote = false            // test builds: --agent-remote (on for this run)
    #if AIRC_TESTING
    /// Test builds: `--agent-remote-port=<n>`, or a check's own port.
    var runRemotePort: UInt16?
    /// Test builds: `--agent-remote-pair-file=<path>` (the end-to-end run, headless): once listening, a pairing code
    /// and the command Settings would show are written there (0600).
    private var runRemotePairFile: String?
    #endif
    private(set) var windows: [Int: AgentWindow] = [:]
    private(set) lazy var tools: [AgentTool] = makeTools()
    /// agentrecall: tools only the Airc Agent's own runs get (its API loop and the person's Claude Code / Codex it runs,
    /// through AgentBridge). Outside apps never read the person's history or tabs (docs/user/agents.md).
    static let agentOnlyTools: Set<String> = ["search_history"]
    /// What an outside app's connection lists and may call.
    var appTools: [AgentTool] { tools.filter { !AgentCenter.agentOnlyTools.contains($0.name) } }
    /// Connections that passed the hello, by session id (main thread).
    private(set) var live: [Int: AgentSession] = [:]
    private var idleTimer: Timer?
    private let logQueue = DispatchQueue(label: "airc.agent.log")
    private(set) var driver: AgentPageDriver?
    let approvals = AgentApprovals()
    private var launched = false
    /// Checks read what happened (AgentSpikeCheck).
    var onEvent: ((String) -> Void)?
    /// Socket and in-process callers keep the refusal for the lifetime of their session.
    /// The test HTTP transport has a fresh session per request, keyed by its owner instead.
    private var httpAccess: [String: AgentSession.Access] = [:]

    private var dataDir: URL { AppPaths.dataDirectory }
    private var settingsFile: URL { dataDir.appendingPathComponent("Agents.json") }
    var logFile: URL { dataDir.appendingPathComponent("AgentLog.jsonl") }
    var socketPath: String { AgentPaths.socket(dataDir: dataDir) }
    var isOn: Bool { settings.enabled || runEnabled }
    var isServing: Bool { server != nil }
    var httpInfo: URL { AgentPaths.httpInfo(dataDir: dataDir) }
    var connectedCount: Int { live.count }

    // MARK: Launch

    /// From the app's launch, once profiles are loaded. True: a headless launch, so no browser window opens.
    func launch(app: AppDelegate) -> Bool {
        self.app = app
        launched = true
        let headlessLaunch = CommandLine.arguments.contains("--agent-headless")
        // launchfix: the notification center's delegate and the server's socket aren't on the launch's path (a rare
        // multi-second wait here held the first window): they come at the launch's first idle with the window up. A
        // headless launch has no window and keeps them here.
        let offPath = LaunchFix.agentsOffLaunchPath && !headlessLaunch
        if offPath { LaunchTimeline.afterInteractive { AgentAttention.install() } } else { AgentAttention.install() }
        DownloadCenter.agentClaim = { [weak self] d, profileID in self?.claimDownload(d, profileID: profileID) ?? false }
        let args = CommandLine.arguments
        headless = args.contains("--agent-headless")
        #if AIRC_TESTING
        runEnabled = args.contains("--agent-server") || headless
        runHTTP = args.contains("--agent-http")
        runRemote = args.contains("--agent-remote")
        runRemotePairFile = args.first { $0.hasPrefix("--agent-remote-pair-file=") }.map { String($0.dropFirst("--agent-remote-pair-file=".count)) }
        runRemotePort = args.first { $0.hasPrefix("--agent-remote-port=") }.flatMap { UInt16($0.dropFirst("--agent-remote-port=".count)) }
        runGrants = args.compactMap { $0.hasPrefix("--agent-grant=") ? String($0.dropFirst("--agent-grant=".count)) : nil }
        if let a = args.first(where: { $0.hasPrefix("--agent-approve=") }) { approvals.automatic = a.hasSuffix("=allow") }
        if let quit = args.first(where: { $0.hasPrefix("--agent-quit-after=") }).flatMap({ Double($0.dropFirst("--agent-quit-after=".count)) }) {
            // Wall-clock time: a Mac that sleeps must not stretch a test run's life (monotonic time stops in sleep).
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + quit) {
                NSLog("Airc agents: --agent-quit-after reached, quitting")
                self.stopAgents(reason: "quit-after")
                NSApp.terminate(nil)
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) { exit(0) }
            }
        }
        #endif
        loadSettings()
        observeAutofill()
        AgentModelSettings.shared.launch(automated: app.options.isAutomated)
        // Scripted runs serve only when a check asks (enableForCheck) or the run says so: a test launch must never
        // put a socket in a folder another run is using, nor ask approvals nobody answers.
        if isOn, !app.options.isAutomated || runEnabled {
            if offPath {
                LaunchTimeline.afterInteractive { [weak self] in
                    let step = LaunchTimeline.begin("agents server")
                    self?.start()
                    step()
                }
            } else {
                start()
            }
        }
        guard headless else { return false }
        #if AIRC_TESTING
        // A scripted headless run (--automated) makes the profiles it grants by name when they don't exist yet.
        if app.options.isAutomated {
            for name in runGrants where !profiles.contains(where: { $0.id == name || $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                _ = try? app.profiles.createProfile(name: name, emoji: "🤖", color: nil)
            }
        }
        #endif
        // No browser window: the engine's profiles stay loaded (a hidden keeper window holds them on Chromium), the
        // server runs, and the Dock icon (badge, menu) is the visible sign. Clicking it opens the browser as usual.
        app.keepProfilesLoaded()
        app.windowSession.browserReady = true
        return true
    }

    private func loadSettings() {
        if let data = try? Data(contentsOf: settingsFile), let s = try? JSONDecoder.agents.decode(Settings.self, from: data) { settings = s }
        // Answers kept under a key that could cover several programs (AgentClientIdentity.isLegacyKey): asked again.
        let before = settings.clients.count
        settings.clients.removeAll { AgentClientIdentity.isLegacyKey($0.key) }
        if settings.clients.count != before { saveSettings() }
    }

    private func saveSettings() {
        guard let data = try? JSONEncoder.agents.encode(settings) else { return }
        _ = AgentPaths.writePrivate(data, to: settingsFile.path)
        changed()
    }

    private func changed() {
        NotificationCenter.default.post(name: AgentCenter.changed, object: self)
    }

    // MARK: On, off, stop

    /// The page driver for agent windows (the server's and the Airc Agent panel's).
    func ensureDriver() {
        guard driver == nil, let app else { return }
        #if canImport(AircCore)
        driver = app.engine is ChromiumEngine ? ChromiumAgentDriver() : WebKitAgentDriver()
        #else
        driver = WebKitAgentDriver()
        #endif
    }

    func start() {
        guard server == nil, app != nil else { return }
        ensureDriver()
        let s = AgentServer(socketPath: socketPath, handler: { [weak self] line, session, reply in
            self?.handle(line, session, reply) ?? reply(nil)
        }, hello: { [weak self] session, answer in
            guard let self else { return answer("Airc is quitting") }
            self.hello(session, answer)   // nil lets the connection in
        })
        if let error = s.start() {
            NSLog("Airc agents: not serving: %@", error)
            onEvent?("server-failed \(error)")
            return
        }
        s.onDisconnect = { [weak self] session in self?.sessionEnded(session) }
        #if AIRC_TESTING
        if runHTTP, let error = s.startHTTP(info: httpInfo) { NSLog("Airc agents: no HTTP: %@", error) }
        #endif
        server = s
        if remoteWanted { startRemote() }
        if runHTTP {
            // HTTP clients' windows have no connection to end with them: 15 idle minutes do.
            idleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.closeIdleWindows() }
            idleTimer?.tolerance = 30
        }
        AgentSetup.refreshStableHelper()
        log(["event": "server-on", "http": runHTTP])
        onEvent?("server-on")
        updateIndicator()
    }

    /// The kill switch: every connection closes and every agent window with it. The server listens again (Stop
    /// isn't Off), unless `off`.
    func stopAgents(reason: String, off: Bool = false) {
        AgentTaskCenter.shared.stopAll("Stopped from the Agents folder.")
        stopRemote()
        server?.stop()
        server = nil
        idleTimer?.invalidate(); idleTimer = nil
        for w in windows.values { AgentActivity.shared.windowClosed(w, .stopped) }
        for w in windows.values { w.close() }
        windows.removeAll()
        live.removeAll()
        approvals.cancelAll()
        log(["event": "stop", "reason": reason])
        onEvent?("stopped \(reason)")
        if !off, isOn, reason != "quit-after" { start() }
        updateIndicator()
    }

    func setEnabled(_ on: Bool) {
        settings.enabled = on
        if !on { runEnabled = false }
        saveSettings()
        if on { start() } else { stopAgents(reason: "off", off: true) }
    }

    // MARK: Other devices (AgentRemote.swift)

    var remoteWanted: Bool { isOn && (settings.remoteEnabled || runRemote) }
    var remotePort: UInt16 {
        #if AIRC_TESTING
        if let p = runRemotePort { return p }
        #endif
        return settings.remotePort.flatMap { UInt16(exactly: $0) } ?? RemoteAgentListener.defaultPort
    }

    /// Settings › Agents › Other devices › "Allow other devices on your Tailscale network".
    func setRemoteEnabled(_ on: Bool) {
        settings.remoteEnabled = on
        if !on { runRemote = false }
        saveSettings()
        if remoteWanted, server != nil { startRemote() } else { stopRemote() }
    }

    private func startRemote() {
        guard remote == nil else { return }
        let r = RemoteAgentListener(port: remotePort, store: remoteStore, handler: { [weak self] line, session, reply in
            self?.handle(line, session, reply) ?? reply(nil)
        }, hello: { [weak self] session, answer in
            guard let self else { return answer("Airc is quitting") }
            self.hello(session, answer)
        })
        r.onChange = { [weak self] in
            #if AIRC_TESTING
            self?.writePairFile()
            #endif
            self?.changed()
        }
        r.onEnded = { [weak self] session in self?.sessionEnded(session) }
        r.onLog = { [weak self] entry in DispatchQueue.main.async { self?.log(entry) } }
        remote = r
        r.start()
        log(["event": "remote-on", "port": Int(remotePort)])
        changed()
    }

    private func stopRemote() {
        guard let r = remote else { return }
        remote = nil
        r.stop()
        log(["event": "remote-off"])
        changed()
    }

    /// The paired devices, newest first.
    var remoteDevices: [RemoteDevice] {
        (remote?.devices ?? remoteStore.load().devices).sorted { $0.paired > $1.paired }
    }

    /// Revoke in Settings: the device's token stops working at once, its sessions and windows end, and its apps'
    /// answers are forgotten (pairing again asks again).
    func revokeDevice(_ id: String) {
        let name = remoteDevices.first { $0.id == id }?.name ?? "?"
        if let remote { remote.revoke(id) } else {
            var r = remoteStore.load()
            r.revoke(id)
            remoteStore.save(r)
        }
        let keys = settings.clients.map(\.key).filter { $0.hasPrefix("remote:\(id)|") }
        for k in keys { removeClient(k) }
        log(["event": "remote-revoked", "device": name])
        onEvent?("remote-revoked \(id)")
        changed()
    }

    /// Settings › Agents › "Show agent pages in front".
    func setShowInFront(_ on: Bool) {
        settings.showInFront = on
        saveSettings()
    }

    /// Settings › Agents › "Keep finished agents for" (minutes; 0: until cleared).
    /// Settings › Agents › an app's rules. A new profile rule ends the app's connections in other profiles (their
    /// windows close); a new blocked site applies to the next call.
    func setProfileRule(_ key: String, _ profileID: String?) {
        guard let i = settings.clients.firstIndex(where: { $0.key == key }) else { return }
        settings.clients[i].profile = profileID
        saveSettings()
        if let profileID {
            let off = live.values.filter { $0.clientKey == key && $0.profileID != nil && $0.profileID != profileID }
            for s in off {
                for w in windows.values where w.ownerKey == s.ownerKey { closeWindow(w, end: .stopped) }
                s.profileID = nil
            }
        }
        onEvent?("client-profile \(key) \(profileID ?? "any")")
    }

    func setBlockedSites(_ key: String, _ sites: [String]) {
        guard let i = settings.clients.firstIndex(where: { $0.key == key }) else { return }
        settings.clients[i].blockedSites = sites.isEmpty ? nil : sites
        saveSettings()
        onEvent?("client-sites \(key) \(sites.joined(separator: ","))")
    }

    /// "example.com" from what the person typed ("https://www.Example.com/x", "example.com").
    static func siteHost(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.isEmpty else { return nil }
        let host = URL(string: t.contains("://") ? t : "https://" + t)?.host ?? t
        let h = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return h.isEmpty || h.contains(" ") ? nil : h
    }

    func setUploadFolder(_ path: String?) {
        settings.uploadFolder = path
        saveSettings()
    }

    func setKeepFinished(minutes: Int) {
        settings.keepFinishedMinutes = max(0, minutes)
        saveSettings()
        AgentActivity.shared.keepChanged()
        changed()
    }

    func setGranted(_ profileID: String, _ granted: Bool) {
        settings.blockedProfiles.removeAll { $0 == profileID }
        if !granted { settings.blockedProfiles.append(profileID) }
        #if AIRC_TESTING
        if granted, !runGrants.isEmpty, !runGrants.contains(profileID) { runGrants.append(profileID) }
        if !granted { runGrants.removeAll { $0 == profileID || profiles.first(where: { $0.id == profileID })?.name.caseInsensitiveCompare($0) == .orderedSame } }
        #endif
        saveSettings()
        // Taking a profile back ends what uses it.
        if !granted { for w in windows.values where w.profileID == profileID { closeWindow(w) } }
    }

    #if AIRC_TESTING
    private func writePairFile() {
        guard let path = runRemotePairFile, let r = remote, let base = remoteBaseURL else { return }
        let code = r.pairingCode ?? r.startPairing()
        let info: [String: Any] = ["code": code, "base": base, "command": AgentCenter.remoteCommand(base: base, code: code)]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.sortedKeys]) { _ = AgentPaths.writePrivate(data, to: path) }
    }

    /// Marketing shots: Settings › Agents › Other devices as if on and listening (made-up addresses, name and devices;
    /// nothing binds, nothing is saved). `nil` puts it back.
    func stageRemoteForMarketing(_ stage: (addresses: [String], host: String, devices: [(name: String, paired: Date, used: Date?, address: String)])?) {
        if let stage {
            guard remote == nil else { return }
            let r = RemoteAgentListener(port: RemoteAgentListener.defaultPort, store: RemoteDeviceStore(keychain: false),
                                        handler: { _, _, reply in reply(nil) }, hello: { _, answer in answer("marketing") })
            r.onChange = { [weak self] in self?.changed() }
            settings.remoteEnabled = true
            remote = r
            r.stageForMarketing(addresses: stage.addresses, host: stage.host, devices: stage.devices)
        } else {
            remote?.cancelPairing()
            remote = nil
            settings.remoteEnabled = false
        }
        changed()
    }

    /// Checks: the tailnet listener on for this run (`--agent-remote` does the same at launch).
    func enableRemoteForCheck() {
        runRemote = true
        if remoteWanted, server != nil { startRemote() }
    }

    /// Checks turn agents on in their own data folder (never the owner's). `grants`: only these profiles for the run.
    func enableForCheck(grants: [String], http: Bool) {
        runEnabled = true
        runGrants = grants
        runHTTP = http
        start()
    }
    #endif

    // MARK: Apps (clients)

    func client(_ key: String) -> AgentClient? { settings.clients.first { $0.key == key } }

    /// Remove in Settings › Agents: forgets the answer, ends the app's connections and closes its windows. Its next
    /// connection asks again.
    func removeClient(_ key: String) {
        settings.clients.removeAll { $0.key == key }
        saveSettings()
        disconnect(clientKey: key, reason: "removed")
    }

    private func disconnect(clientKey key: String, reason: String) {
        let ended = live.values.filter { $0.clientKey == key }
        for s in ended {
            live[s.id] = nil
            for w in windows.values where w.ownerKey == s.ownerKey { closeWindow(w, end: .stopped) }
            AgentActivity.shared.sessionEnded(s.ownerKey, .stopped)
        }
        server?.disconnect { $0.clientKey == key }
        remote?.disconnect { $0.clientKey == key }
        if !ended.isEmpty { log(["event": "client-" + reason, "client": ended[0].client]) }
        onEvent?("client-\(reason) \(key)")
        updateIndicator()
    }

    private func remember(_ identity: AgentClientIdentity, allowed: Bool) {
        settings.clients.removeAll { $0.key == identity.key }
        settings.clients.append(AgentClient(key: identity.key, name: identity.displayName, detail: identity.detail,
                                            allowed: allowed, decided: Date(), lastUsed: allowed ? Date() : nil))
        saveSettings()
    }

    // MARK: Stop one app, Take over (the Agents folder, Watch)

    static func stoppedMessage(_ name: String) -> String {
        "The person stopped \(name) in Airc, so Airc refuses its calls. They can let it work again from the Agents folder in Airc's sidebar, or Settings › Agents."
    }

    /// A tools/call refusal for this connection, before the tool runs.
    func refusal(for s: AgentSession) -> String? {
        guard let key = s.clientKey, let c = client(key) else { return nil }
        if c.stopped == true { return AgentCenter.stoppedMessage(c.name) }
        if !c.allowed { return "You chose not to let \(c.name) use Airc. To change that: Airc › Settings › Agents." }
        return nil
    }

    func isStopped(_ clientKey: String) -> Bool { client(clientKey)?.stopped == true }

    /// Stop in the Agents folder or Watch: the app's agent windows close, its connections stay open but every call
    /// fails with a clear message, and new connections are refused, until the person allows it again.
    func stopClient(_ key: String) {
        // The Airc Agent panel (Agent/AgentBridge.swift): Stop ends its run; there's no app to refuse later.
        // agentparallel: every Airc Agent task (one row's Stop goes through stopRow).
        if key == AgentBridge.clientKey { return AgentTaskCenter.shared.stopAll("Stopped from the Agents folder.") }
        if let i = settings.clients.firstIndex(where: { $0.key == key }) {
            settings.clients[i].stopped = true
            saveSettings()
        } else if live.values.contains(where: { $0.clientKey == key }) {
            // An app Airc asks every time (nothing remembered to refuse later): its connections end.
            return disconnect(clientKey: key, reason: "stopped")
        }
        let sessions = live.values.filter { $0.clientKey == key }
        for s in sessions {
            for w in windows.values where w.ownerKey == s.ownerKey { closeWindow(w, end: .stopped) }
            AgentActivity.shared.sessionEnded(s.ownerKey, .stopped)
        }
        log(["event": "client-stopped", "client": sessions.first?.client ?? key])
        onEvent?("client-stopped \(key)")
        updateIndicator()
    }

    func allowAgain(_ key: String) {
        guard let i = settings.clients.firstIndex(where: { $0.key == key }), settings.clients[i].stopped == true else { return }
        settings.clients[i].stopped = nil
        saveSettings()
        onEvent?("client-allowed-again \(key)")
    }

    /// Commit only after the live page has a destination. The handle dies before any
    /// outstanding tool can reply or a sibling can become the window's next target.
    func tookOver(_ w: AgentWindow, tab: Int, page: EngineTab) {
        let row = AgentActivityModel.rowID(window: w.id, tab: tab)
        w.access.windows[w.id, default: AgentTabAccess()].take(tab, active: w.activeTabID == tab)
        w.cancelCalls(on: tab)
        AgentAttention.dismissToast(for: row)
        AgentNeedsYou.withdraw(rowID: row)
        AgentActivity.shared.tookOver(row, page: page)
        log(["event": "taken-over", "client": w.client, "window": w.id, "tab": tab])
        onEvent?("taken-over \(w.id) \(w.clientName ?? w.client)")
    }

    /// Outside clients have no Today row yet. Move first, then drop the agent's
    /// reference. A refused move leaves the same handle, activity and page intact.
    func takeOver(window id: Int, tab tabID: Int, into c: WindowController) -> String? {
        guard let w = windows[id], let page = w.tab(tabID), !page.isClosed, !w.isHosted(page),
              c.app?.store === c.store else { return "The agent's page is gone." }
        let spaces = c.windowSpaces.filter { $0.profileID == w.profileID }
        guard let space = spaces.first(where: { $0.id == w.spaceID })
                ?? spaces.first(where: { $0.id == c.currentSpaceID }) ?? spaces.first else {
            return "No Space in this window uses the agent's profile."
        }
        guard c.adoptMovedPage(page, inSpace: space.id) else {
            return "Airc couldn't move this page into the window."
        }
        tookOver(w, tab: tabID, page: page)
        _ = w.detach(tabID)
        if w.tabs.isEmpty { closeWindow(w) }
        c.focusTakenPage(page)
        updateIndicator()
        return nil
    }

    /// Hand back: the person's tab `tabID` in `c` (a page they took over) goes back into agent window `w` as the same
    /// page: the same WebContents / WKWebView, so its history, scroll position and typed form text stay; nothing is
    /// loaded again. The tab leaves the person's sidebar (not archived: it's the agent's again), and the blank page the
    /// run's new window opened with closes. Nil when done, else why not (then the person keeps the tab).
    func handBack(tab tabID: String, from c: WindowController, into w: AgentWindow, as agentTabID: Int?) -> String? {
        guard windows[w.id] === w else { return "The agent's window is gone." }
        guard let page = c.engineTab(for: tabID), !page.isClosed else { return "The page is gone." }
        guard page.profile === w.profile else { return "The page is in another profile than the agent's." }
        let spaceID = c.store.tab(tabID)?.spaceID ?? c.currentSpaceID
        if c.shownTabID == tabID || c.visibleTabIDs.contains(tabID) {
            // The window shows its next tab first, so the page view isn't on its card when it leaves.
            if let next = c.nextFreeTab(afterClosing: tabID, inSpace: spaceID) { c.show(next.id, focus: false) } else { c.showEmpty() }
        }
        guard let released = c.releasePage(tabID) else { return "The page is gone." }
        do {
            try w.engineWindow.moveTab(released, profile: w.profile, to: w.engineWindow.hostView)
        } catch {
            // The engine couldn't move it: the person keeps it.
            c.adopt(released, as: tabID)
            c.show(tabID)
            return "Airc couldn't move this page back to the agent (\(error))."
        }
        try? c.store.forgetTab(tabID)
        let blanks = w.tabs.filter { $0.tab !== released && ($0.tab.url == nil || $0.tab.url?.absoluteString == "about:blank") }.map(\.id)
        let id = w.reattach(released, as: agentTabID)
        blanks.forEach { w.closeTab($0) }
        w.select(id)
        // The window's "the person took over" note is over: the page is the agent's again.
        w.access.windows[w.id]?.handBack(id)
        log(["event": "handed-back", "client": w.client, "window": w.id])
        onEvent?("handed-back \(w.id) \(id)")
        updateIndicator()
        return nil
    }

    // MARK: Profiles

    var profiles: [Profile] { app?.store.orderedProfiles ?? [] }

    func isGranted(_ p: Profile) -> Bool {
        #if AIRC_TESTING
        if !runGrants.isEmpty {
            return runGrants.contains(p.id) || runGrants.contains { $0.caseInsensitiveCompare(p.name) == .orderedSame }
        }
        #endif
        return !settings.blockedProfiles.contains(p.id)
    }

    var grantedProfiles: [Profile] { profiles.filter(isGranted) }

    func resolveProfile(_ ask: String) -> Result<Profile, AgentReason> {
        let byID = profiles.filter { $0.id == ask }
        let byName = profiles.filter { $0.name.caseInsensitiveCompare(ask.trimmingCharacters(in: .whitespaces)) == .orderedSame }
        guard let p = byID.first ?? (byName.count == 1 ? byName.first : nil) else {
            return .failure(AgentReason(byName.count > 1 ? "Several profiles are named \(ask): use its id from list_profiles." : "No profile \(ask) is open to agents."))
        }
        guard isGranted(p) else { return .failure(AgentReason("The profile \(p.name) isn't open to agents. In Airc: Settings › Agents › Profiles.")) }
        return .success(p)
    }

    /// The Airc Agent panel's session (in process, no socket): live while its run has a window.
    func admitPanel(_ s: AgentSession) {
        live[s.id] = s
        log(["event": "connect", "session": s.id, "client": s.client, "app": s.clientName ?? s.client, "via": s.via])
        updateIndicator()
    }

    func endPanel(_ s: AgentSession, _ end: AgentTabRow.End) {
        for w in windows.values where w.ownerKey == s.ownerKey { closeWindow(w, end: end) }
        AgentActivity.shared.sessionEnded(s.ownerKey, end)
        if live.removeValue(forKey: s.id) != nil { log(["event": "disconnect", "session": s.id, "client": s.client]) }
        updateIndicator()
    }

    // MARK: The hello

    /// The hello's answer: nil lets the connection in. An app Airc hasn't seen waits for the person's answer.
    func hello(_ session: AgentSession, _ answer: @escaping (String?) -> Void) {
        guard isOn else { return answer("Agents are off in Airc (Settings › Agents).") }
        if let ask = session.requestedProfile {
            switch resolveProfile(ask) {
            case .success(let p): session.profileID = p.id
            case .failure(let why): return answer(why.text)
            }
        }
        let resolved = AgentClientIdentity.resolve(session: session)
        // The app's profile rule (Settings › Agents): it works in that profile only.
        if let rule = client(resolved.key)?.profile, profiles.contains(where: { $0.id == rule }) {
            if let asked = session.profileID, asked != rule, let p = profiles.first(where: { $0.id == rule }) {
                return answer("\(client(resolved.key)?.name ?? "This app") may only use the profile \(p.name) (Airc › Settings › Agents).")
            }
            session.profileID = rule
        }
        // Asked on every connection: this connection's own key, so no other connection shares its answer.
        let identity = resolved.remember ? resolved
            : AgentClientIdentity(key: "\(resolved.key)#\(session.id)", displayName: resolved.displayName,
                                  detail: resolved.detail, kind: resolved.kind, pid: resolved.pid, remember: false)
        session.clientKey = identity.key
        session.clientName = identity.displayName
        let admit = { [weak self] in
            guard let self else { return answer("Airc is quitting") }
            if let i = self.settings.clients.firstIndex(where: { $0.key == identity.key }) {
                self.settings.clients[i].lastUsed = Date()
                self.saveSettings()
            }
            // One profile open to agents: the connection uses it without asking.
            if session.profileID == nil, self.grantedProfiles.count == 1 { session.profileID = self.grantedProfiles[0].id }
            if let profile = session.profileID { session.spaceID = self.space(for: session, profileID: profile) }
            self.live[session.id] = session
            self.log(["event": "connect", "session": session.id, "client": session.client, "app": identity.displayName, "via": session.via])
            self.onEvent?("connect \(session.client)")
            self.updateIndicator()
            answer(nil)
        }
        if let known = client(identity.key) {
            if known.stopped == true {
                onEvent?("refused-stopped \(identity.key)")
                return answer(AgentCenter.stoppedMessage(known.name))
            }
            guard known.allowed else {
                onEvent?("refused \(identity.key)")
                return answer("You chose not to let \(known.name) use Airc. To change that: Airc › Settings › Agents.")
            }
            return admit()
        }
        onEvent?("asking \(identity.key)")
        approvals.ask(identity, profiles: grantedProfiles.map(\.name)) { [weak self] decision in
            guard let self else { return answer("Airc is quitting") }
            switch decision {
            case .allow:
                if identity.remember { self.remember(identity, allowed: true) }
                self.onEvent?("allowed \(identity.key)")
                admit()
            case .deny:
                if identity.remember { self.remember(identity, allowed: false) }
                self.onEvent?("denied \(identity.key)")
                answer("You chose not to let \(identity.displayName) use Airc. To change that: Airc › Settings › Agents.")
            case .noAnswer:
                self.onEvent?("unanswered \(identity.key)")
                answer("Airc asked whether \(identity.displayName) may use it, and got no answer. Connect again to be asked again.")
            }
        }
    }

    private func sessionEnded(_ session: AgentSession) {
        // A socket client's windows go with it (Claude Code starts its MCP servers per session).
        for w in windows.values where w.ownerKey == session.ownerKey { closeWindow(w) }
        AgentActivity.shared.sessionEnded(session.ownerKey, .done)
        if live.removeValue(forKey: session.id) != nil {
            log(["event": "disconnect", "session": session.id, "client": session.client])
            onEvent?("disconnect \(session.client)")
        }
        updateIndicator()
    }

    // MARK: Requests

    private func handle(_ line: Data, _ session: AgentSession, _ reply: @escaping (Data?) -> Void) {
        // HTTP (test builds): each request names its profile (X-Airc-Profile).
        if !session.persistent { session.access = httpAccess[session.ownerKey, default: AgentSession.Access()] }

        if !session.persistent, session.profileID == nil, let ask = session.requestedProfile, case .success(let p) = resolveProfile(ask) {
            session.profileID = p.id
        }
        if !session.persistent, !isOn { return reply(AgentMCP.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32000, "message": "Agents are off in Airc."]])) }
        // A removed app's connection may still have a request in flight.
        if session.persistent, live[session.id] == nil {
            return reply(AgentMCP.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32000, "message": "This connection was ended in Airc."]]))
        }
        var call: AgentActivity.Call?
        AgentMCP.handle(line, session: session, tools: appTools, gate: { [weak self] _ in
            self?.refusal(for: session)
        }, began: { [weak self] tool, args in
            guard let self else { return }
            call = AgentActivity.shared.began(tool, args, session: session, center: self)
        }, log: { [weak self] tool, result, ms in
            self?.logCall(tool, session, result, ms)
            if let c = call { AgentActivity.shared.finished(c, isError: result.isError) }
        }, reply: reply)
    }

    func session(_ s: AgentSession) -> Result<Profile, AgentReason> {
        guard let id = s.profileID, let p = profiles.first(where: { $0.id == id }) else {
            return .failure(AgentReason("Choose a profile first: list_profiles, then use_profile."))
        }
        guard isGranted(p) else { return .failure(AgentReason("The profile \(p.name) is no longer open to agents.")) }
        return .success(p)
    }

    func listProfiles(_ s: AgentSession) -> AgentResult {
        let open = profileRule(s).map { r in grantedProfiles.filter { $0.id == r.id } } ?? grantedProfiles
        let list: [[String: Any]] = open.map { ["id": $0.id, "name": $0.name, "emoji": $0.emoji, "inUse": $0.id == s.profileID] }
        return .json(["profiles": list, "otherProfiles": profiles.count - open.count,
                      "note": "Each profile has its own signed-in sites. Private windows are never open to agents."])
    }

    /// The profile an app is held to (Settings › Agents), if any and still there.
    func profileRule(_ s: AgentSession) -> Profile? {
        guard let id = s.clientKey.flatMap(client)?.profile else { return nil }
        return profiles.first { $0.id == id }
    }

    func useProfile(_ ask: String, _ s: AgentSession) -> AgentResult {
        switch resolveProfile(ask) {
        case .failure(let why): return .error(why.text)
        case .success(let p):
            if let rule = profileRule(s), rule.id != p.id {
                return .error("This app may only use the profile \(rule.name) (Airc › Settings › Agents).")
            }
            if let current = s.profileID, current != p.id, !mine(s).isEmpty {
                return .error("This connection has windows in another profile. Close them, or reconnect, to use \(p.name).")
            }
            s.profileID = p.id
            // An explicit choice before any window opens supersedes the hello's default. With live windows the
            // connection keeps their launch Space, even if use_profile is repeated after the person switches.
            if mine(s).isEmpty { s.spaceID = nil }
            s.spaceID = space(for: s, profileID: p.id)
            return .json(["profile": ["id": p.id, "name": p.name]])
        }
    }

    /// Resolve once, before an asynchronous profile load. A profile can have several Spaces: use the person's
    /// current one, then the last one they used for that profile. The first is only a fallback for an unseen profile.
    /// A surviving session keeps its Space across UI switches; a deleted/reassigned Space is resolved again.
    private func space(for s: AgentSession, profileID: String) -> String? {
        guard let store = app?.store else { return nil }
        func valid(_ id: String?) -> String? {
            id.flatMap { store.space($0)?.profileID == profileID ? $0 : nil }
        }
        if let id = valid(s.spaceID) { return id }
        // Per-request transports still share their existing windows with this client.
        if let id = mine(s).compactMap({ valid($0.spaceID) }).first { return id }
        let all = app?.controllers ?? []
        let front = all.first { $0.window.isKeyWindow } ?? all.first { $0.window.isMainWindow } ?? all.first
        let ordered = front.map { f in [f] + all.filter { $0 !== f } } ?? all
        if let id = ordered.compactMap({ valid($0.currentSpaceID) }).first { return id }
        if let id = ordered.compactMap({ valid($0.lastShownSpace(ofProfile: profileID)) }).first { return id }
        return valid(store.selectedSpace.id) ?? store.spaces(usingProfile: profileID).first?.id
    }

    func mine(_ s: AgentSession) -> [AgentWindow] {
        windows.values.filter { $0.ownerKey == s.ownerKey && $0.profileID == s.profileID }.sorted { $0.id < $1.id }
    }

    func isAgentTab(_ tab: EngineTab) -> Bool {
        windows.values.contains { $0.tabs.contains { $0.tab === tab } }
    }

    func agentWindow(of tab: EngineTab) -> AgentWindow? {
        windows.values.first { $0.tabs.contains { $0.tab === tab } }
    }

    func describe(_ w: AgentWindow) -> [String: Any] {
        let tab = w.activeTab
        return ["window": w.id, "width": Int(w.size.width), "height": Int(w.size.height), "tabs": w.tabs.count,
                "tab": w.activeTabID.map { $0 as Any } ?? NSNull(), "title": tab?.title ?? "", "url": tab?.url?.absoluteString ?? "",
                "loading": tab?.isLoading ?? false, "onScreen": false, "key": w.window.isKeyWindow]
    }

    func tabList(_ w: AgentWindow) -> [[String: Any]] {
        w.tabs.map { ["tab": $0.id, "title": $0.tab.title, "url": $0.tab.url?.absoluteString ?? "", "loading": $0.tab.isLoading,
                      "shown": $0.id == w.activeTabID] }
    }

    func listWindows(_ s: AgentSession) -> AgentResult {
        if case .failure(let why) = session(s) { return .error(why.text) }
        return .json(["windows": mine(s).map(describe)])
    }

    func openWindow(_ a: [String: Any], _ s: AgentSession, _ done: @escaping (AgentResult) -> Void) {
        let profile: Profile
        switch session(s) { case .failure(let why): return done(.error(why.text)); case .success(let p): profile = p }
        guard let app, let driver else { return done(.error("Airc isn't ready.")) }
        guard mine(s).count < 8 else { return done(.error("This connection has 8 agent windows open: close one first.")) }
        let url: URL?
        if let raw = a["url"] {
            guard let u = allowedURL(raw) else { return done(.error("Only http(s) addresses (or about:blank).")) }
            if let why = siteRefusal(u, s) { return done(.error(why)) }
            url = u
        } else { url = nil }
        let width = CGFloat(max(320, min(2560, a["width"] as? Int ?? 1280)))
        let height = CGFloat(max(240, min(1600, a["height"] as? Int ?? 800)))
        let visible = (a["keepVisible"] as? Bool) ?? true    // checks compare the engine's hidden-window behaviour
        let launchSpace = space(for: s, profileID: profile.id)
        s.spaceID = launchSpace
        app.profiles.whenLoaded(profile.id, { [weak self] engineProfile in
            guard let self else { return }
            // The connection may have ended (or been removed) while the profile loaded.
            guard !s.persistent || self.live[s.id] != nil else { return done(.error("This connection was ended in Airc.")) }
            let w = AgentWindow(engine: app.engine, profile: engineProfile, profileID: profile.id, ownerKey: s.ownerKey,
                                client: s.client, size: CGSize(width: width, height: height), driver: driver, keepsVisible: visible,
                                spaceID: launchSpace)
            w.access = s.access
            if !s.persistent { self.httpAccess[s.ownerKey] = s.access }
            w.clientName = s.clientName ?? s.client
            w.clientKey = s.clientKey
            w.onTabsChanged = { [weak self, weak w] in
                guard let self, let w, self.windows[w.id] === w else { return }
                AgentActivity.shared.windowChanged(w)
            }
            self.windows[w.id] = w
            s.currentWindow = w.id
            self.updateIndicator()
            self.onEvent?("window-open \(w.id)")
            w.openTab(url) { id in
                guard let tab = w.tab(id) else { return done(.error(w.missingTab(id))) }
                guard url != nil else { return done(.json(self.describe(w))) }
                let reply = w.trackCall(on: id, done)
                self.waitForLoad(w, tab, timeout: 15) { result in
                    reply(result.isError ? result : .json(self.describe(w)))
                }
            }
        }, failed: { done(.error("The profile couldn't load.")) })
    }

    func closeWindow(_ w: AgentWindow, end: AgentTabRow.End = .done) {
        guard windows[w.id] != nil else { return }
        windows[w.id] = nil
        AgentActivity.shared.windowClosed(w, end)
        w.close()
        onEvent?("window-close \(w.id)")
        updateIndicator()
    }

    private func closeIdleWindows() {
        for w in windows.values where w.ownerKey.hasPrefix("http-") && Date().timeIntervalSince(w.lastUsed) > 900 { closeWindow(w) }
    }

    func withWindow(_ a: [String: Any], _ s: AgentSession, _ done: @escaping (AgentResult) -> Void,
                    page: Bool = false, _ body: (AgentWindow) -> Void) {
        let current = s.currentWindow.flatMap { windows[$0] != nil || s.access.windows[$0] != nil ? $0 : nil }
        let id = (a["window"] as? Int) ?? current ?? mine(s).last?.id
        if let id, let message = s.access.windows[id]?.refusal(tab: a["tab"] as? Int, page: page, closed: windows[id] == nil) {
            s.leftDown = false
            return done(.error(message))
        }
        if case .failure(let why) = session(s) { return done(.error(why.text)) }
        guard let id, let w = windows[id], w.ownerKey == s.ownerKey, w.profileID == s.profileID else {
            return done(.error(a["window"] == nil ? "No agent window yet: open_window first." : "No such agent window in this connection's profile."))
        }
        s.currentWindow = w.id
        w.lastUsed = Date()
        // agentparkcpu: an idle parked page draws at the engine's hidden rate; a tool call (a wait for its whole
        // duration) brings it back to full rate first.
        if let tab = w.activeTab, !tab.isClosed { w.driver.wake(tab, for: (a["duration"] as? NSNumber)?.doubleValue ?? 0) }
        body(w)
    }

    /// `onBlockedPage`: the tool may run while the shown page is on a site the app may never open (navigate away, back).
    func withTab(_ a: [String: Any], _ s: AgentSession, _ done: @escaping (AgentResult) -> Void, onBlockedPage: Bool = false,
                 _ body: (AgentWindow, EngineTab, @escaping (AgentResult) -> Void) -> Void) {
        withWindow(a, s, done, page: true) { w in
            guard let tab = w.activeTab, !tab.isClosed else { return done(.error("The window has no tab: open_tab first.")) }
            // A link or redirect can land on a blocked site: nothing acts on or reads it.
            if !onBlockedPage, let why = siteRefusal(tab.url, s) { return done(.error(why + " Navigate elsewhere or close the tab.")) }
            guard let handle = w.activeTabID else { return done(.error("The tab closed.")) }
            body(w, tab, w.trackCall(on: handle, done))
        }
    }

    // MARK: Saved logins (fill only)

    /// The engine's saved-login rows for agent pages, by tab, as they arrive (never a password: username and site).
    private(set) var loginRows: [ObjectIdentifier: (rows: [[String: String]], at: Date)] = [:]
    private var autofillObserved = false

    /// Agent pages' saved-login rows come here instead of a window's list (nobody would see one).
    private func observeAutofill() {
        #if canImport(AircCore)
        guard !autofillObserved, let chromium = app?.engine as? ChromiumEngine else { return }
        autofillObserved = true
        let previous = chromium.autofillSuggestionsDidChange
        chromium.autofillSuggestionsDidChange = { [weak self] page, items in
            if let self, self.isAgentTab(page) {
                let key = ObjectIdentifier(page)
                // The first arrival's time counts: the engine ignores a choice in the rows' first 500 ms.
                if items.isEmpty { self.loginRows[key] = nil } else { self.loginRows[key] = (items, self.loginRows[key]?.at ?? Date()) }
                return
            }
            previous?(page, items)
        }
        #endif
    }

    func clearLoginRows(_ tab: EngineTab) { loginRows[ObjectIdentifier(tab)] = nil }

    // MARK: The log (metadata only, never content)

    func log(_ entry: [String: Any]) {
        var e = entry
        e["t"] = ISO8601DateFormatter().string(from: Date())
        let file = logFile
        logQueue.async {
            guard var data = try? JSONSerialization.data(withJSONObject: e, options: [.sortedKeys]) else { return }
            data.append(0x0A)
            _ = AgentPaths.writePrivate(data, to: file.path, append: true)
        }
    }

    func logCall(_ tool: String, _ s: AgentSession, _ result: AgentResult, _ ms: Double) {
        var e: [String: Any] = ["event": "call", "tool": tool, "session": s.id, "client": s.client, "via": s.via,
                                "ok": !result.isError, "ms": Int(ms.rounded())]
        if let p = s.profileID { e["profile"] = p }
        if let id = s.currentWindow, let w = windows[id] {
            e["window"] = id
            e["host"] = w.activeTab?.url?.host ?? ""
        }
        // Sizes only: how much went back, never what.
        e["bytes"] = result.content.reduce(0) { $0 + (($1["text"] as? String)?.utf8.count ?? 0) + (($1["data"] as? String)?.count ?? 0) }
        log(e)
    }

    // MARK: What the person sees

    /// The Dock icon: how many tasks wait for the person (agentux3: a click there goes to the oldest), else ✦ while an
    /// agent is connected or has a window open.
    func updateIndicator() {
        let busy = !live.isEmpty || !windows.isEmpty
        let waiting = launched ? AgentAttention.count : 0
        let label: String? = waiting > 0 ? "\(waiting)" : busy ? "✦" : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
        changed()
    }

    var badgeShown: Bool { NSApp.dockTile.badgeLabel != nil }

    /// The connected apps' names, for the Dock menu and Settings.
    var connectedNames: [String] { Array(Set(live.values.map { $0.clientName ?? $0.client })).sorted() }

    /// Dock menu › Agents: who is connected, Stop Agents, Settings.
    func addDockItems(to menu: NSMenu) {
        guard launched else { return }
        let item = NSMenuItem(title: "Agents", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "Agents")
        let status: String
        if !live.isEmpty {
            status = "\(connectedNames.joined(separator: ", ")) · \(windows.count) window\(windows.count == 1 ? "" : "s")"
        } else {
            status = isOn ? "On, no app connected" : "Off"
        }
        let head = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        head.isEnabled = false
        sub.addItem(head)
        let stop = AgentMenuItem("Stop Agents") { [weak self] in self?.stopAgents(reason: "person") }
        stop.isEnabled = !live.isEmpty || !windows.isEmpty
        sub.addItem(stop)
        sub.addItem(.separator())
        sub.addItem(AgentMenuItem("Agents Settings…") { [weak self] in
            self?.app?.showSettings(page: .agents)
            NSApp.activate(ignoringOtherApps: true)
        })
        item.submenu = sub
        // First, so the menu's own items keep their places (Little Arc's stay last).
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
    }
}

/// An app the person answered: allowed or not, remembered per app.
struct AgentClient: Codable, Identifiable, Equatable {
    var key: String
    var name: String
    var detail: String
    var allowed: Bool
    var decided: Date
    var lastUsed: Date?
    /// The person pressed Stop for this app (the Agents folder): it's refused until they allow it again.
    var stopped: Bool?
    /// Settings › Agents rules: the one profile the app may use (nil: any open profile, asked or the only one), and
    /// sites (hosts, subdomains included) it may never open.
    var profile: String?
    var blockedSites: [String]?
    var id: String { key }
}

extension JSONEncoder {
    static var agents: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}

extension JSONDecoder {
    static var agents: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// Why a profile can't be used, in words for the agent.
struct AgentReason: Error {
    let text: String
    init(_ text: String) { self.text = text }
}

/// A Dock menu item that runs a closure.
final class AgentMenuItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}
