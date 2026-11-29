// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AVFoundation
import MachO
import ObjectiveC
import WebKit

/// macOS's "Airc would like to access the microphone/camera" comes only after the person allowed the site in Airc's own
/// card (micprompt). WebKit asks macOS first: its getUserMedia calls +[AVCaptureDevice requestAccessForMediaType:…]
/// before it asks the app (UserMediaPermissionRequestManagerProxy::requestSystemValidation), so any page or ad frame
/// could put the system prompt up on load. Airc answers WebKit's macOS request itself:
///   - the page's getUserMedia went through Airc's wrapper (askScript posts which kind, the frame's origin is WebKit's): the
///     request waits while Airc's card asks; Allow → macOS is asked now (the system prompt follows Airc's); Never
///     allow, the ×, a hidden tab or an agent window (nobody shows the card) → "no", macOS isn't asked;
///   - nothing asked through the wrapper (a page that took getUserMedia from a fresh frame): "no".
/// Once macOS has said yes WebKit asks the app directly (webView(_:requestMediaCapturePermissionFor:…)): the same card,
/// unless this site was just allowed. Web Speech (SpeechRecognition.start) is the same: WebKit asks macOS for Speech
/// Recognition and the microphone first, so that request waits for the card too. Decisions last for the session (WebKit
/// keeps no per-site settings).
/// Chromium asks macOS only after its own site prompt was allowed (PermissionBubbleMediaAccessHandler), so its calls
/// pass unchanged. Nothing here reads or changes macOS's privacy settings.
enum CaptureConsent {
    enum Kind: String, CaseIterable { case camera, microphone }

    /// The app's prompt center (PagePrompts.swift): shows the card for the page that asked.
    static var request: ((EngineTab, PagePrompt) -> Void)?

    // MARK: Asks (the profile's first user script, WebKitProfile)

    static let messageName = "aircCaptureAsk"
    /// Tells Airc which page asks, before WebKit asks macOS: getUserMedia (on the prototype, which exists at document
    /// start; the media bridge binds through it) and SpeechRecognition.start, in every frame. A page posting here
    /// itself gains nothing: an ask only lets Airc show its own card for that page.
    static let askScript = """
    (function () {
      var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageName);
      if (!h || window.__aircCaptureAsk) return;
      try { Object.defineProperty(window, '__aircCaptureAsk', { value: true }); } catch (e) {}
      var send = Function.prototype.call.bind(h.postMessage);
      function ask(k) { try { send(h, k); } catch (e) {} }
      function like(f, o) { try { Object.defineProperty(f, 'toString', { value: function () { return Function.prototype.toString.call(o); } }); } catch (e) {} return f; }
      var P = window.MediaDevices && window.MediaDevices.prototype, gum = P && P.getUserMedia;
      if (typeof gum === 'function') {
        P.getUserMedia = like(function getUserMedia(c) {
          if (c && c.video) ask('camera');
          if (c && c.audio) ask('microphone');
          return gum.apply(this, arguments);
        }, gum);
      }
      ['SpeechRecognition', 'webkitSpeechRecognition'].forEach(function (name) {
        var R = window[name], S = R && R.prototype, start = S && S.start;
        if (typeof start !== 'function' || start.__aircAsk) return;
        S.start = like(function start() { ask('microphone'); return startOriginal.apply(this, arguments); }, start);
        var startOriginal = start;
        try { Object.defineProperty(S.start, '__aircAsk', { value: true }); } catch (e) {}
      });
    })();
    """

    private struct Ask {
        weak var tab: EngineTab?
        let origin: String
        var kinds: Set<Kind>
        let at: Date
        var used = false
    }
    private static var asks: [Ask] = []
    /// How long a page's ask stays a reason to hold WebKit's macOS request (constraint validation comes first).
    static let askWindow: TimeInterval = 15

    /// A page's getUserMedia or SpeechRecognition.start, from the ask script, before it reaches the engine.
    static func pageAsked(_ kind: Kind, tab: EngineTab, origin: String) {
        #if AIRC_TESTING
        trace("ask \(kind.rawValue) \(origin)")
        #endif
        let now = Date()
        asks.removeAll { $0.tab == nil || now.timeIntervalSince($0.at) > askWindow }
        // getUserMedia({video, audio}) posts camera then microphone: one ask.
        if let i = asks.lastIndex(where: { $0.tab === tab && $0.origin == origin && !$0.used && now.timeIntervalSince($0.at) < 0.5 }) {
            asks[i].kinds.insert(kind)
        } else {
            asks.append(Ask(tab: tab, origin: origin, kinds: [kind], at: now))
        }
    }

    // MARK: Decisions (per profile and origin, this session)

    private static var decisions: [String: [Kind: Bool]] = [:]
    /// Airc's card just said Allow for these kinds: WebKit's next macOS request and app decision for the origin pass.
    private struct Ticket { let key: String; let kinds: Set<Kind>; let until: Date }
    private static var tickets: [Ticket] = []

    private static func key(_ tab: EngineTab, _ origin: String) -> String { "\(tab.profile.directory)|\(origin)" }

    private static func decided(_ key: String, _ kinds: Set<Kind>) -> Bool? {
        let d = decisions[key] ?? [:]
        if kinds.contains(where: { d[$0] == false }) { return false }
        return kinds.allSatisfy { d[$0] == true } ? true : nil
    }

    /// A ticket stays for its minute: WebKit asks macOS per kind, then the app, for the one request.
    private static func hasTicket(_ key: String, _ kinds: Set<Kind>) -> Bool {
        let now = Date()
        tickets.removeAll { $0.until < now }
        return tickets.contains { $0.key == key && kinds.isSubset(of: $0.kinds) }
    }

    // MARK: Airc's card

    private static var pending: [String: (PromptAnswer) -> Void] = [:]
    private static var lastID = 0

    /// Asks with Airc's card; `done` gets true for Allow. Hidden tabs wait for their tab; nobody shows it → false.
    private static func ask(_ tab: EngineTab, origin: String, kinds: Set<Kind>, _ done: @escaping (Bool) -> Void) {
        let k = key(tab, origin)
        if let d = decided(k, kinds) { return done(d) }
        guard let request, !tab.isClosed else { return done(false) }
        lastID += 1
        let id = "wm\(lastID)"
        pending[id] = { answer in
            switch answer {
            case .allow(let remember):
                if remember { for kind in kinds { decisions[k, default: [:]][kind] = true } }
                tickets.append(Ticket(key: k, kinds: kinds, until: Date().addingTimeInterval(60)))
                done(true)
            case .block:
                for kind in kinds { decisions[k, default: [:]][kind] = false }
                done(false)
            default:
                done(false)
            }
        }
        let ordered = Kind.allCases.filter(kinds.contains).map(\.rawValue)
        #if AIRC_TESTING
        trace("card \(id) \(origin) \(ordered)")
        #endif
        request(tab, .permission(.init(id: id, origin: origin, kinds: ordered)))
    }

    /// The person answered the card (PromptCenter.resolve).
    static func resolve(_ id: String, answer: PromptAnswer) {
        pending.removeValue(forKey: id)?(answer)
    }

    static func owns(_ id: String) -> Bool { id.hasPrefix("wm") }

    // MARK: WebKit's app decision (WebKitTab's WKUIDelegate)

    static func decide(tab: EngineTab?, frame: WKFrameInfo, type: WKMediaCaptureType,
                       _ decision: @escaping (WKPermissionDecision) -> Void) {
        guard let tab, let origin = origin(of: frame.securityOrigin) else { return decision(.deny) }
        #if AIRC_TESTING
        trace("decide \(origin) type \(type.rawValue)")
        #endif
        let kinds: Set<Kind> = switch type {
        case .camera: [.camera]
        case .microphone: [.microphone]
        default: [.camera, .microphone]
        }
        let k = key(tab, origin)
        if hasTicket(k, kinds) { return decision(.grant) }
        ask(tab, origin: origin, kinds: kinds) { decision($0 ? .grant : .deny) }
    }

    /// "https://example.com:8443", as the page scripts give a frame's origin (WebKitEngine+PageScripts.swift).
    static func origin(of o: WKSecurityOrigin) -> String? {
        guard !o.protocol.isEmpty, !o.host.isEmpty else { return nil }
        return "\(o.protocol)://\(o.host.contains(":") ? "[\(o.host)]" : o.host)" + (o.port > 0 ? ":\(o.port)" : "")
    }

    // MARK: WebKit's macOS request

    private static var original: IMP?
    private static let selector = NSSelectorFromString("requestAccessForMediaType:completionHandler:")
    private typealias RequestAccess = @convention(c) (AnyClass, Selector, NSString, @escaping @convention(block) (Bool) -> Void) -> Void

    /// At launch, before any page: Airc takes WebKit's call to macOS.
    static func install() {
        #if AIRC_TESTING
        // micprompt's tripwire (infra/micprobe) goes under Airc's hook, so even an allowed request never reaches macOS.
        if let lib = ProcessInfo.processInfo.environment["MICPROBE_DYLIB"], !lib.isEmpty { _ = dlopen(lib, RTLD_NOW) }
        #endif
        guard original == nil, let m = class_getClassMethod(AVCaptureDevice.self, selector) else { return }
        let replacement: @convention(block) (AnyClass, NSString, @escaping @convention(block) (Bool) -> Void) -> Void = { _, type, done in
            let fromWebKit = calledFromWebKit(Thread.callStackReturnAddresses)
            DispatchQueue.main.async { systemAsked(AVMediaType(rawValue: type as String), fromWebKit: fromWebKit, done) }
        }
        original = method_setImplementation(m, imp_implementationWithBlock(replacement))
        // Web Speech: WebKit asks macOS for Speech Recognition before the microphone and the app. Speech.framework
        // loads when a page first uses it; its class is taken as soon as it is there.
        installSpeechIfLoaded()
        _dyld_register_func_for_add_image { _, _ in CaptureConsent.installSpeechIfLoaded() }
    }

    private static var speechOriginal: IMP?
    private static let speechLock = NSLock()
    private static let speechSelector = NSSelectorFromString("requestAuthorization:")
    private typealias RequestSpeech = @convention(c) (AnyClass, Selector, @escaping @convention(block) (Int) -> Void) -> Void

    static func installSpeechIfLoaded() {
        speechLock.lock(); defer { speechLock.unlock() }
        guard speechOriginal == nil, let cls = objc_getClass("SFSpeechRecognizer") as? AnyClass,
              let m = class_getClassMethod(cls, speechSelector) else { return }
        let replacement: @convention(block) (AnyClass, @escaping @convention(block) (Int) -> Void) -> Void = { cls, done in
            let fromWebKit = calledFromWebKit(Thread.callStackReturnAddresses)
            DispatchQueue.main.async {
                guard fromWebKit else { return askMacOSForSpeech(cls, done) }
                // 1 = SFSpeechRecognizerAuthorizationStatusDenied
                gate(.microphone) { allowed in allowed ? askMacOSForSpeech(cls, done) : done(1) }
            }
        }
        speechOriginal = method_setImplementation(m, imp_implementationWithBlock(replacement))
    }

    private static func askMacOSForSpeech(_ cls: AnyClass, _ done: @escaping @convention(block) (Int) -> Void) {
        #if AIRC_TESTING
        if testRefuses("speechRecognition") { return done(1) }
        #endif
        guard let speechOriginal else { return done(1) }
        unsafeBitCast(speechOriginal, to: RequestSpeech.self)(cls, speechSelector, done)
    }

    private static func askMacOS(_ type: AVMediaType, _ done: @escaping @convention(block) (Bool) -> Void) {
        #if AIRC_TESTING
        if testRefuses(type == .audio ? "microphone" : type == .video ? "camera" : type.rawValue) { return done(false) }
        #endif
        guard let original else { return done(false) }
        unsafeBitCast(original, to: RequestAccess.self)(AVCaptureDevice.self, selector, type.rawValue as NSString, done)
    }

    private static func systemAsked(_ type: AVMediaType, fromWebKit: Bool, _ done: @escaping @convention(block) (Bool) -> Void) {
        #if AIRC_TESTING
        trace("macOS request \(type.rawValue) from \(fromWebKit ? "WebKit" : "another caller")")
        #endif
        guard fromWebKit else { return askMacOS(type, done) }
        let kind: Kind? = type == .audio ? .microphone : type == .video ? .camera : nil
        guard let kind else { return done(false) }
        gate(kind) { allowed in allowed ? askMacOS(type, done) : done(false) }
    }

    /// WebKit wants to ask macOS for `kind`: true once Airc's card allowed the page that asked (or just did).
    private static func gate(_ kind: Kind, _ done: @escaping (Bool) -> Void) {
        #if AIRC_TESTING
        trace("gate \(kind.rawValue): \(asks.count) asks")
        #endif
        let now = Date()
        // The page that asked for this kind most recently (WebKit handles one request per page at a time).
        guard let i = asks.lastIndex(where: { $0.tab != nil && !$0.used && $0.kinds.contains(kind) && now.timeIntervalSince($0.at) < askWindow }),
              let tab = asks[i].tab else {
            // A request Airc just allowed asks macOS once per kind (the camera after the microphone, speech then the
            // microphone): its ticket covers them.
            if tickets.contains(where: { $0.kinds.contains(kind) && $0.until > now }) { return done(true) }
            NSLog("Airc: refused a macOS %@ request that no Airc prompt allowed", kind.rawValue)
            return done(false)
        }
        asks[i].used = true
        let origin = asks[i].origin, kinds = asks[i].kinds
        if hasTicket(key(tab, origin), [kind]) { return done(true) }
        ask(tab, origin: origin, kinds: kinds, done)
    }

    /// Who called: the first image below Airc's own executable and the system's runtime libraries (libobjc, Swift,
    /// dispatch) is WebKit.framework for WebKit's request, Chromium's framework for Chromium's.
    private static func calledFromWebKit(_ stack: [NSNumber]) -> Bool {
        let me = Bundle.main.executablePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        for n in stack.prefix(16) {
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: n.uintValue), &info) != 0, let f = info.dli_fname else { continue }
            let path = String(cString: f)
            if path == me || path.hasPrefix("/usr/lib/") || path.contains("micprobe") { continue }
            return path.contains("/WebKit.framework/")
        }
        return false
    }

    #if AIRC_TESTING
    /// What the gate saw, in order (micprompt prints it).
    private(set) static var traced: [String] = []
    static func trace(_ line: String) { traced.append(String(format: "%.3f ", Date().timeIntervalSince1970) + line) }
    /// Every request that got past Airc to macOS's door in this run (micprompt checks their order).
    struct MacOSRequest { let kind: String; let at: Date }
    private(set) static var macOSRequests: [MacOSRequest] = []
    /// Automated runs never really ask macOS (common.md: no camera or microphone in tests; a test build's grant would
    /// be the owner's): the request is recorded and answered "no". AIRC_MEDIA_PROMPT_CHECKS=1 (by hand) still asks.
    private static func testRefuses(_ kind: String) -> Bool {
        macOSRequests.append(MacOSRequest(kind: kind, at: Date()))
        guard LaunchOptions.current.isAutomated, ProcessInfo.processInfo.environment["AIRC_MEDIA_PROMPT_CHECKS"] != "1" else { return false }
        NSLog("Airc (test): a macOS %@ request answered no without asking macOS", kind)
        return true
    }
    /// Checks: what Airc decided in this run, by origin and kind.
    static var decisionsForChecks: [String: [Kind: Bool]] { decisions }
    #endif
}
