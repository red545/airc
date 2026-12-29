// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit

/// Keeps every profile's engine profile loaded (SP-1: all profiles stay loaded) and makes new
/// profiles instant (SP-11): one spare engine profile is prepared ahead and handed out on create.
///
/// The spare (code review H6) has one folder name, persisted in the store and reused on every launch until New Profile
/// adopts it, so no orphan folders pile up. The first card or profile menu loads it. Create replenishes it
/// at idle, leaving Chromium's spare renderer with the active profile until another card or menu opens.
/// Every spare folder Airc creates is recorded; `removeOrphanSpares`
/// deletes recorded ones that no profile uses, and never anything else.
final class ProfileHost {
    let store: SpacesStore
    let engine: BrowserEngine
    private var loaded: [String: EngineProfile] = [:]      // profile ID → engine profile
    private var waiting: [String: [(EngineProfile?) -> Void]] = [:]
    /// One slot, including while its asynchronous load is in flight.
    private var spare: (directory: String, profile: EngineProfile?, warmRenderer: Bool)?
    #if AIRC_TESTING
    var spareForCheck: EngineProfile? { spare?.profile }
    #endif
    private static let spareKey = "spareEngineDirectory"
    private static let createdSparesKey = "createdSpareEngineDirectories"
    /// Each engine profile as it loads (the window applies per-profile engine settings, e.g. MEM-3's timeout).
    var didLoad: ((EngineProfile) -> Void)?
    /// Each engine profile as it loads, for the app's profile keeper (WIN-7, AppDelegate.keepProfilesLoaded): kept apart
    /// from `didLoad`, which others chain.
    var keepLoaded: ((EngineProfile) -> Void)?
    /// Install profile protection before a caller can navigate its first page.
    var beforeUse: ((EngineProfile, String, @escaping () -> Void) -> Void)?

    init(store: SpacesStore, engine: BrowserEngine) {
        self.store = store
        self.engine = engine
    }

    /// Loads every profile. `first` (the launch's visible profiles) load at once; the others start only when those
    /// are ready, one after another, so their engine bring-up and blocking setup stay off the launch's critical path
    /// (a page that asks for one sooner loads it then, `whenLoaded`). `completion` runs when all are ready.
    func loadAll(first: Set<String> = [], completion: @escaping () -> Void) {
        // A restored backup can reuse a profile ID with a different engine directory.
        // Forget the binding, not the browser data; loading below binds the restored directory.
        loaded = loaded.filter { store.profile($0.key)?.engineDirectory == $0.value.directory }
        let profiles = store.orderedProfiles
        var remaining = profiles.count
        guard remaining > 0 else { return completion() }
        let one: (EngineProfile?) -> Void = { _ in
            remaining -= 1
            if remaining == 0 { completion() }
        }
        let early = profiles.filter { first.contains($0.id) }
        guard !early.isEmpty, early.count < profiles.count else { return profiles.forEach { load($0, one) } }
        var later = profiles.filter { !first.contains($0.id) }
        func next() {
            guard !later.isEmpty else { return }
            let p = later.removeFirst()
            // A main-queue turn between profiles: input and frames go first.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                LaunchTimeline.mark("background profile \(p.name)")
                self.load(p) { e in one(e); next() }
            }
        }
        var earlyLeft = early.count
        for p in early {
            load(p) { e in
                one(e)
                earlyLeft -= 1
                if earlyLeft == 0 { next() }
            }
        }
    }

    /// Each profile once it is ready to use (its blocking rules installed), by its Airc profile ID: windows opened
    /// before then show their page (AppDelegate.profileBecameReady).
    func onReady(_ block: @escaping (String) -> Void) { readyObservers.append(block) }
    private var readyObservers: [(String) -> Void] = []
    /// Whether the profile's engine profile is loaded and ready.
    func isReady(_ profileID: String) -> Bool { loaded[profileID] != nil }

    func engineProfile(for profileID: String) -> EngineProfile? { loaded[profileID] }

    /// The Airc profile an engine profile belongs to.
    func profileID(for engineProfile: EngineProfile) -> String? {
        loaded.first { $0.value === engineProfile }?.key
    }
    var loadedProfiles: [EngineProfile] { Array(loaded.values) }

    /// Runs `block` once the profile's engine profile is loaded (immediately if it is). `failed` runs instead when the
    /// profile doesn't exist or its engine profile can't load.
    func whenLoaded(_ profileID: String, _ block: @escaping (EngineProfile) -> Void, failed: (() -> Void)? = nil) {
        if let p = loaded[profileID] { return block(p) }
        guard let profile = store.profile(profileID) else { failed?(); return }
        load(profile) { e in if let e { block(e) } else { failed?() } }
    }

    private func load(_ p: Profile, _ done: @escaping (EngineProfile?) -> Void) {
        if let e = loaded[p.id] { return done(e) }
        if waiting[p.id] != nil {
            waiting[p.id]!.append(done)
            return
        }
        waiting[p.id] = [done]
        let engineLoad = LaunchTimeline.begin("profile engine load \(p.name)")
        engine.loadProfile(directory: p.engineDirectory) { [weak self] e in
            engineLoad()
            guard let self else { return }
            guard let e else {
                let blocks = self.waiting.removeValue(forKey: p.id) ?? []
                blocks.forEach { $0(nil) }; return
            }
            // linklaunch: the launch's first page's renderer (Chromium) starts now, while the window and the blocking
            // rules get ready, instead of after them (~0.1–0.2 s of a link's way to its first paint). Its first
            // navigation takes it; WebKit has none.
            if !Self.warmedLaunchRenderer {
                Self.warmedLaunchRenderer = true
                #if AIRC_TESTING
                if !LinkLaunchBaseline.enabled { e.warmSpareRenderer() }
                #else
                e.warmSpareRenderer()
                #endif
            }
            self.finishLoading(e, id: p.id)
        }
    }

    private static var warmedLaunchRenderer = false

    private func finishLoading(_ e: EngineProfile, id: String) {
        let gate = LaunchTimeline.begin("profile gate \(store.profile(id)?.name ?? id)")
        // Settings › Passwords, before the profile's first page can load (the engine keeps it in memory only).
        PasswordFilling.apply(e, profileID: id)
        let ready = { [weak self] in
            gate()
            guard let self else { return }
            self.loaded[id] = e
            self.keepLoaded?(e); self.didLoad?(e)
            let blocks = self.waiting.removeValue(forKey: id) ?? []
            blocks.forEach { $0(e) }
            self.readyObservers.forEach { $0(id) }
        }
        if let beforeUse { beforeUse(e, id, ready) } else { ready() }
    }

    /// The spare's folder name, kept across launches until New Profile adopts it.
    private(set) var spareDirectory: String? {
        get { store.localValue(Self.spareKey) }
        set { store.setLocalValue(Self.spareKey, newValue) }
    }

    /// Every spare folder Airc created and no profile has adopted yet.
    private var createdSpares: [String] {
        get { (store.localValue(Self.createdSparesKey)?.split(separator: "\n").map(String.init)) ?? [] }
        set { store.setLocalValue(Self.createdSparesKey, newValue.isEmpty ? nil : newValue.joined(separator: "\n")) }
    }

    /// Only a successful Create in the card predicts another one. Sync and other bulk
    /// callers shouldn't create a spare folder. Keep the work out of Create's frame.
    func replenishSpareAfterCreate() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, qos: .utility) { [weak self] in
            self?.prepareSpare(warmRenderer: false)
        }
    }

    /// Opening a card during replenishment promotes that load instead of starting another.
    func prepareSpare(warmRenderer: Bool = true) {
        if let spare {
            if warmRenderer && !spare.warmRenderer {
                self.spare?.warmRenderer = true
                spare.profile?.warmSpareRenderer()
            }
            return
        }
        let dir: String
        if let d = spareDirectory, !store.storedProfileUses(engineDirectory: d) {
            dir = d
        } else {
            var d = "Profile-" + newID().prefix(8)
            while store.storedProfileUses(engineDirectory: d) { d = "Profile-" + newID().prefix(8) }
            dir = d
            // Recorded before the engine creates the folder, so a crash can't leave an unrecorded one.
            createdSpares = createdSpares.filter { $0 != dir } + [dir]
            spareDirectory = dir
        }
        spare = (dir, nil, warmRenderer)
        engine.loadProfile(directory: dir) { [weak self] e in
            // A fast Create can already have adopted this folder and started the next spare.
            guard let self, self.spare?.directory == dir else { return }
            guard let e, self.spareDirectory == dir else { self.spare = nil; return }
            let ready = { [weak self] in
                guard let self, self.spare?.directory == dir else { return }
                self.spare?.profile = e
                if self.spare?.warmRenderer == true { e.warmSpareRenderer() }
            }
            MainActor.assumeIsolated {
                if let center = BlockingCenter.shared { center.prepareSpare(e, completion: ready) }
                else { ready() }
            }
        }
    }

    /// Creates a profile in the store and binds it to the spare engine profile, so it is usable in
    /// the same frame. A spare folder from an earlier launch is adopted even when it isn't loaded yet.
    func createProfile(name: String, emoji: String, color: RGBA?) throws -> Profile {
        let choices = AircProfileColor.choices
        let designed = color.map(Self.designedColor) ?? RGBA(choices[store.state.profiles.count % choices.count])
        var p = try store.createProfile(name: name, emoji: emoji, color: designed)
        if let dir = spareDirectory, !store.storedProfileUses(engineDirectory: dir) {
            try store.updateProfile(p.id) { $0.engineDirectory = dir }
            p.engineDirectory = dir
            spareDirectory = nil
            createdSpares = createdSpares.filter { $0 != dir }
            let prepared = spare
            spare = nil
            if let prepared, prepared.directory == dir, let engineProfile = prepared.profile {
                waiting[p.id] = waiting[p.id] ?? []
                finishLoading(engineProfile, id: p.id)
            } else {
                load(p) { _ in }
            }
        } else {
            spare = nil
            load(p) { _ in }
        }
        return p
    }

    /// Profile colours are `AircProfileColor.choices` (design.md §7 "Profile colours", visual review #14). Any other
    /// colour (Arc's pastel swatches from older builds or an import) becomes the nearest choice.
    static func designedColor(_ c: RGBA) -> RGBA {
        let choices = AircProfileColor.choices
        if choices.contains(where: { RGBA($0).hex == c.hex }) { return c }
        return RGBA(choices[AircProfileColor.nearestChoice(to: c.aircColor)])
    }

    /// Converts stored profile colours to the designed ones, once per profile (a converted colour is left alone).
    static func migrateColors(in store: SpacesStore) {
        for p in store.orderedProfiles {
            let c = designedColor(p.color)
            if c.hex != p.color.hex { try? store.updateProfile(p.id) { $0.color = c } }
        }
    }

    /// Deletes spare folders Airc recorded creating that no profile uses and that aren't the current spare (left by a
    /// crash between creating a spare and recording its adoption). Never touches a folder it didn't record.
    func removeOrphanSpares() {
        let current = spareDirectory
        for dir in createdSpares where dir != current {
            if store.storedProfileUses(engineDirectory: dir) {
                createdSpares = createdSpares.filter { $0 != dir }
                continue
            }
            #if canImport(AircCore)
            if let chromium = engine as? ChromiumEngine {
                chromium.deleteUnloadedProfile(directory: dir) { [weak self] result in
                    if result["deleted"] as? Bool == true {
                        self?.createdSpares = self?.createdSpares.filter { $0 != dir } ?? []
                    }
                }
                continue
            }
            #endif
            engine.loadProfile(directory: dir) { [weak self] e in
                guard let self else { return }
                guard let e else { return }
                self.engine.deleteProfile(e) { ok in
                    if ok { self.createdSpares = self.createdSpares.filter { $0 != dir } }
                }
            }
        }
    }

    /// Deletes the profile's browser data, then its record (only once no Space uses it). The record goes only after
    /// the engine deleted the data, so cookies and passwords never stay on disk with nothing pointing at them, and a
    /// profile that isn't loaded is loaded to be deleted (code review M7). Per-profile caches are cleared with it.
    func deleteProfile(_ profileID: String, completion: @escaping (Bool) -> Void) {
        guard case .success = store.canDeleteProfile(profileID), let profile = store.profile(profileID) else {
            return completion(false)
        }
        let finish: (Bool) -> Void = { [weak self] ok in
            guard let self, ok else { return completion(false) }
            self.loaded[profileID] = nil
            do { try self.store.deleteProfile(profileID) } catch { return completion(false) }
            SuggestionService.shared.clear(profileID: profileID)
            ServicePreviewCenter.shared.forget(profileID: profileID)   // its tab pictures and site previews (P11a)
            completion(true)
        }
        if let e = loaded[profileID] { return engine.deleteProfile(e, completion: finish) }
        engine.loadProfile(directory: profile.engineDirectory) { [weak self] e in
            guard let self, let e else { return finish(false) }
            self.engine.deleteProfile(e, completion: finish)
        }
    }
}
