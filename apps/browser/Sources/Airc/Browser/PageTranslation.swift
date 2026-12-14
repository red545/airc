// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import NaturalLanguage
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// "Translate to English" in the page's context menu, like Chrome's and Arc's, on both engines.
///
/// Chromium's own item and its Google translate service need a Google API key, which Airc's build doesn't have, and
/// the engine removes Chromium's translate items from the menu (airc_context_menu.mm, RemoveViewlessItems). Airc translates with Apple's Translation framework instead (macOS 15 or later):
/// on this Mac, never through a server. The first time a language pair is used, macOS asks to download its
/// language files from Apple. Page text is read and written by a small page script (both engines' `evaluate`), the
/// way Chrome's translate script rewrites text nodes, so "Show Original" puts the page's own text back without a
/// reload. Everything runs on the main thread (menus, engine calls); the async loop is main-actor isolated.
final class PageTranslation {
    static let shared = PageTranslation()

    static let translateID = "translate.page"
    static let showOriginalID = "translate.original"
    static let showOriginalTitle = "Show Original"

    /// One translated (or translating) page.
    final class Job {
        weak var tab: EngineTab?
        let url: URL?
        let source: String
        let target: String
        var translated = false
        var stopped = false
        /// Text segments written into the page (the check reads it).
        private(set) var segments = 0
        fileprivate var hostView: NSView?
        fileprivate weak var host: PageTranslationHost?
        init(tab: EngineTab, source: String, target: String, host: PageTranslationHost) {
            self.tab = tab
            url = tab.url
            self.source = source
            self.target = target
            self.host = host
        }
        fileprivate func add(_ n: Int) { segments += n }
    }

    private var jobs: [ObjectIdentifier: Job] = [:]
    /// The language found for a tab's page, keyed by the page's URL (a navigation makes it stale).
    private var detected: [ObjectIdentifier: (url: URL?, language: String?)] = [:]

    // MARK: Availability and languages

    /// Apple's Translation framework runs on macOS 15 or later.
    static var isAvailable: Bool {
        #if AIRC_TESTING
        if testTranslator != nil { return true }
        #endif
        #if canImport(Translation)
        if #available(macOS 15.0, *) { return true }
        #endif
        return false
    }

    /// The person's first preferred language: what pages are translated into.
    static var targetLanguage: String {
        #if AIRC_TESTING
        if let t = testTarget { return t }
        #endif
        return Locale.preferredLanguages.first ?? "en"
    }

    /// "English" for "en-GB": the menu and toasts are English, like the rest of Airc's UI.
    static func displayName(_ language: String) -> String {
        let code = Locale.Language(identifier: language).languageCode?.identifier ?? language
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? language
    }

    /// Same language for translation purposes: the language code, and the script where one is given (zh-Hans/Hant).
    static func sameLanguage(_ a: String, _ b: String) -> Bool {
        let x = Locale.Language(identifier: a), y = Locale.Language(identifier: b)
        guard x.languageCode == y.languageCode else { return false }
        guard let s = x.script, let t = y.script else { return true }
        return s == t
    }

    /// The page's language from a sample of its text (NaturalLanguage, on this Mac), else its `lang` attribute.
    static func language(text: String, declared: String) -> String? {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        if letters >= 24 {
            let r = NLLanguageRecognizer()
            r.processString(String(text.prefix(4000)))
            if let best = r.languageHypotheses(withMaximum: 1).max(by: { $0.value < $1.value }),
               best.key != .undetermined, best.value >= 0.6 {
                return best.key.rawValue
            }
        }
        let d = declared.trimmingCharacters(in: .whitespaces)
        return d.isEmpty ? nil : d
    }

    // MARK: Menu

    /// The item for a page's context menu: "Translate to <language>", or "Show Original" on a translated page. Only on
    /// the page itself (not a link, image, field or selection), and not when the page is already in that language.
    func menuItems(for tab: EngineTab, context: [String: Any]) -> [[String: String]] {
        guard Self.isAvailable, Self.isPageContext(context), Self.translatable(tab.url) else { return [] }
        if job(for: tab) != nil { return [["id": Self.showOriginalID, "title": Self.showOriginalTitle]] }
        let target = Self.targetLanguage
        if let known = detected[ObjectIdentifier(tab)], known.url == tab.url, let language = known.language,
           Self.sameLanguage(language, target) {
            return []
        }
        return [["id": Self.translateID, "title": "Translate to \(Self.displayName(target))"]]
    }

    /// Chromium's context has the link, media type, selection and whether it's a field; WebKit's says the same with
    /// `linkURL`/`mediaType` placeholders and `hasSelection` (WebKitPageContextMenu).
    static func isPageContext(_ context: [String: Any]) -> Bool {
        let link = (context["linkURL"] as? String) ?? ""
        let media = (context["mediaType"] as? Int) ?? 0
        let selection = ((context["selection"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return link.isEmpty && media == 0 && selection.isEmpty && context["editable"] as? Bool != true
            && context["hasSelection"] as? Bool != true
    }

    static func translatable(_ url: URL?) -> Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https" || scheme == "file"
    }

    /// The tab's job while its page is the one that was translated.
    func job(for tab: EngineTab) -> Job? {
        guard let job = jobs[ObjectIdentifier(tab)] else { return nil }
        guard job.url == tab.url, !tab.isClosed else { end(job); return nil }
        return job
    }

    // MARK: Detection

    /// After the shown page finishes loading: learns its language, so the menu can leave the item out on pages already
    /// in the person's language. One short page read; nothing leaves the Mac.
    func pageDidLoad(_ tab: EngineTab) {
        guard Self.isAvailable, Self.translatable(tab.url), !tab.isLoading else { return }
        let id = ObjectIdentifier(tab), url = tab.url
        if let known = detected[id], known.url == url { return }
        if detected.count > 256 { detected = detected.filter { id == $0.key } }
        detect(tab) { [weak self] language in
            guard tab.url == url else { return }
            self?.detected[id] = (url, language)
        }
    }

    private func detect(_ tab: EngineTab, completion: @escaping (String?) -> Void) {
        tab.evaluate(Self.sampleScript) { value in
            let row = value as? [String: Any]
            let text = row?["text"] as? String ?? "", declared = row?["lang"] as? String ?? ""
            DispatchQueue.global(qos: .userInitiated).async {
                let language = Self.language(text: text, declared: declared)
                DispatchQueue.main.async { completion(language) }
            }
        }
    }

    // MARK: Commands

    /// "Translate to …": finds the page's language, checks the pair, then translates the page in place.
    func translate(_ tab: EngineTab, host: PageTranslationHost) {
        guard Self.isAvailable, job(for: tab) == nil else { return }
        let target = Self.targetLanguage, url = tab.url
        detect(tab) { [weak self, weak tab, weak host] language in
            guard let self, let tab, let host, tab.url == url, self.job(for: tab) == nil else { return }
            self.detected[ObjectIdentifier(tab)] = (url, language)
            guard let language else {
                host.showTranslationToast("Airc couldn't tell this page's language", detail: nil, action: nil, duration: 3)
                return
            }
            guard !Self.sameLanguage(language, target) else {
                host.showTranslationToast("This page is already in \(Self.displayName(target))", detail: nil, action: nil, duration: 3)
                return
            }
            self.availability(from: language, to: target) { supported in
                guard supported else {
                    host.showTranslationToast("Can't translate \(Self.displayName(language)) to \(Self.displayName(target))",
                                              detail: "on this Mac", action: nil, duration: 4)
                    return
                }
                guard tab.url == url, self.job(for: tab) == nil else { return }
                let job = Job(tab: tab, source: language, target: target, host: host)
                self.jobs[ObjectIdentifier(tab)] = job
                host.showTranslationToast("Translating to \(Self.displayName(target))…", detail: nil, action: nil, duration: 60)
                self.start(job, host: host)
            }
        }
    }

    /// "Show Original": the page's own text back, at once, without a reload.
    func showOriginal(_ tab: EngineTab) {
        guard let job = jobs[ObjectIdentifier(tab)] else { return }
        end(job)
        tab.evaluate(Self.revertScript, completion: nil)
    }

    private func end(_ job: Job) {
        job.stopped = true
        job.hostView?.removeFromSuperview()
        job.hostView = nil
        if let tab = job.tab, jobs[ObjectIdentifier(tab)] === job { jobs[ObjectIdentifier(tab)] = nil }
        jobs = jobs.filter { $0.value !== job }
    }

    private func availability(from source: String, to target: String, completion: @escaping (Bool) -> Void) {
        #if AIRC_TESTING
        if Self.testTranslator != nil { return completion(true) }
        #endif
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            Task { @MainActor in
                let status = await LanguageAvailability().status(from: Locale.Language(identifier: source),
                                                                 to: Locale.Language(identifier: target))
                switch status {
                case .installed, .supported: completion(true)
                case .unsupported: completion(false)
                @unknown default: completion(false)
                }
            }
            return
        }
        #endif
        completion(false)
    }

    private func start(_ job: Job, host: PageTranslationHost) {
        #if AIRC_TESTING
        if let fake = Self.testTranslator {
            Task { @MainActor in await self.run(job, translator: fake) }
            return
        }
        #endif
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            // A session lives only inside SwiftUI's translationTask; a hidden 1-point view in the window hosts it, and
            // macOS shows its language download prompt there the first time a pair is used.
            let configuration = TranslationSession.Configuration(source: Locale.Language(identifier: job.source),
                                                                 target: Locale.Language(identifier: job.target))
            let view = NSHostingView(rootView: TranslationTaskView(configuration: configuration) { [weak self] session in
                do {
                    try await session.prepareTranslation()
                } catch {
                    await MainActor.run { self?.failed(job, reason: "Translation was cancelled") }
                    return
                }
                await self?.run(job, translator: SessionTranslator(session))
            })
            view.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
            view.alphaValue = 0
            view.setAccessibilityElement(false)
            guard let content = host.translationWindow?.contentView else { return failed(job, reason: nil) }
            content.addSubview(view)
            job.hostView = view
            return
        }
        #endif
        failed(job, reason: nil)
    }

    private func failed(_ job: Job, reason: String?) {
        guard !job.stopped else { return }
        let host = job.host
        end(job)
        job.tab?.evaluate(Self.revertScript, completion: nil)
        host?.showTranslationToast("Couldn't translate this page", detail: reason, action: nil, duration: 4)
    }

    /// Batches of the page's untranslated text out, translations back in; then, while the page stays, the text it
    /// adds later (a MutationObserver in the page script queues it).
    @MainActor private func run(_ job: Job, translator: PageTextTranslating) async {
        guard let tab = job.tab, !job.stopped else { return }
        let installed = await Self.evaluate(tab, Self.installScript(target: job.target))
        guard installed as? Bool == true || (installed as? NSNumber)?.boolValue == true else {
            return failed(job, reason: nil)
        }
        var quiet = 0   // polls in a row that found nothing new: a quiet page is polled less often
        while !job.stopped {
            guard let tab = job.tab, !tab.isClosed, tab.url == job.url else { break }
            // A page out of its window (another tab is shown) waits; its added text is translated when it's back.
            if job.translated, tab.view.window == nil {
                try? await Task.sleep(nanoseconds: Self.pollInterval)
                continue
            }
            let taken = await Self.evaluate(tab, Self.takeScript)
            if job.stopped { break }
            if taken as? String == "gone" { break }   // a new document: nothing of ours is left in it
            guard let texts = taken as? [String] else {
                if !job.translated { return failed(job, reason: nil) }
                try? await Task.sleep(nanoseconds: Self.pollInterval)
                continue
            }
            if texts.isEmpty {
                if !job.translated {
                    job.translated = true
                    let from = Self.displayName(job.source)
                    job.host?.showTranslationToast("Translated from \(from)", detail: nil,
                                                   action: (Self.showOriginalTitle, { [weak self, weak tab] in
                                                       if let tab { self?.showOriginal(tab) }
                                                   }), duration: 8)
                }
                quiet += 1
                try? await Task.sleep(nanoseconds: quiet > 20 ? Self.quietPollInterval : Self.pollInterval)
                continue
            }
            quiet = 0
            let translations: [String?]
            do {
                translations = try await translator.translate(texts)
            } catch {
                if !job.translated { return failed(job, reason: nil) }
                try? await Task.sleep(nanoseconds: Self.pollInterval)
                continue
            }
            if job.stopped { break }
            let values: [Any] = translations.map { t -> Any in if let t { return t } else { return NSNull() } }
            let json = (try? JSONSerialization.data(withJSONObject: values))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            _ = await Self.evaluate(tab, Self.putScript(json))
            job.add(translations.compactMap { $0 }.count)
        }
        if !job.stopped { end(job) }
    }

    static let pollInterval: UInt64 = 1_500_000_000
    static let quietPollInterval: UInt64 = 4_000_000_000

    @MainActor private static func evaluate(_ tab: EngineTab, _ script: String) async -> Any? {
        await withCheckedContinuation { continuation in
            tab.evaluate(script) { continuation.resume(returning: $0) }
        }
    }

    // MARK: Page scripts

    /// Up to ~3000 characters of the page's text and its `lang`, for detection.
    static let sampleScript = """
    (function(){var b=document.body;if(!b)return {lang:document.documentElement.lang||'',text:''};
    var w=document.createTreeWalker(b,NodeFilter.SHOW_TEXT,{acceptNode:function(n){var p=n.parentElement;
    return p&&!/^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|CODE|PRE)$/i.test(p.tagName)?1:3}});var s='',n;
    while((n=w.nextNode())&&s.length<3000){s+=n.nodeValue+' '}
    return {lang:document.documentElement.getAttribute('lang')||'',text:s.replace(/\\s+/g,' ')}})()
    """

    /// Installs the page's translation state (once per document): which text nodes still need translating, and each
    /// translated node's original text. Skips code, fields, editable areas and `translate="no"`/`.notranslate`, as
    /// Chrome does. Returns true.
    static func installScript(target: String) -> String {
        let lang = (try? JSONSerialization.data(withJSONObject: [target])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"en\"]"
        return """
        (function(){var K=Symbol.for('airc.translate');if(globalThis[K])return true;
        var SKIP=/^(HEAD|SCRIPT|STYLE|NOSCRIPT|TEMPLATE|TEXTAREA|INPUT|SELECT|OPTION|CODE|PRE|KBD|SAMP|VAR|SVG|MATH|CANVAS|IFRAME|OBJECT)$/i;
        var root=document.documentElement;
        var st={orig:new Map(),done:new WeakMap(),pending:new Set(),batch:[],lang:root.getAttribute('lang')};
        function blocked(e){for(;e&&e.nodeType===1;e=e.parentElement){if(SKIP.test(e.tagName)||e.isContentEditable||
          e.getAttribute('translate')==='no'||(e.classList&&e.classList.contains('notranslate')))return true}return false}
        function consider(n){var v=n.nodeValue;if(!v||v===st.done.get(n)||!/\\p{L}/u.test(v))return;
          if(blocked(n.parentElement))return;st.pending.add(n)}
        function scan(r){if(!r)return;if(r.nodeType===3){consider(r);return}
          if(r.nodeType!==1&&r.nodeType!==9&&r.nodeType!==11)return;
          var w=document.createTreeWalker(r,NodeFilter.SHOW_TEXT),n;while((n=w.nextNode()))consider(n)}
        st.take=function(max,chars){var out=[],used=0;st.batch=[];
          for(var n of Array.from(st.pending)){
            if(!n.isConnected||n.nodeValue===st.done.get(n)){st.pending.delete(n);continue}
            var t=n.nodeValue.trim();if(!t){st.pending.delete(n);continue}
            if(out.length&&(out.length>=max||used+t.length>chars))break;
            st.pending.delete(n);st.batch.push([n,t]);out.push(t);used+=t.length}
          return out};
        st.put=function(texts){for(var i=0;i<st.batch.length;i++){var n=st.batch[i][0],t=texts[i];
            if(typeof t!=='string')continue;var v=n.nodeValue;
            if(v.trim()!==st.batch[i][1]){consider(n);continue}
            var lead=v.match(/^\\s*/)[0],trail=v.slice(lead.length).match(/\\s*$/)[0],nv=lead+t+trail;
            st.orig.set(n,v);st.done.set(n,nv);n.nodeValue=nv}
          st.batch=[];return st.pending.size};
        st.revert=function(){st.obs.disconnect();
          st.orig.forEach(function(v,n){if(n.nodeValue===st.done.get(n))n.nodeValue=v});
          if(st.lang===null)root.removeAttribute('lang');else root.setAttribute('lang',st.lang);
          delete globalThis[K];return true};
        st.obs=new MutationObserver(function(list){for(var m of list){
          if(m.type==='characterData')consider(m.target);else for(var a of m.addedNodes)scan(a)}});
        st.obs.observe(root,{childList:true,subtree:true,characterData:true});
        scan(document.body||root);root.setAttribute('lang',\(lang)[0]);
        Object.defineProperty(globalThis,K,{value:st,configurable:true});return true})()
        """
    }

    /// The next batch of untranslated text (at most 40 segments, ~4000 characters), or "gone" on a new document.
    static let takeScript = "(function(){var s=globalThis[Symbol.for('airc.translate')];return s?s.take(40,4000):'gone'})()"

    static func putScript(_ json: String) -> String {
        "(function(t){var s=globalThis[Symbol.for('airc.translate')];return s?s.put(t):-1})(\(json))"
    }

    static let revertScript = "(function(){var s=globalThis[Symbol.for('airc.translate')];return s?s.revert():false})()"

    #if AIRC_TESTING
    /// Checks: a local translator in place of Apple's (no download prompt, same on every Mac), and a fixed target.
    static var testTranslator: PageTextTranslating?
    static var testTarget: String?
    var testJobs: [Job] { Array(jobs.values) }
    func testDetected(_ tab: EngineTab) -> String?? {
        detected[ObjectIdentifier(tab)].map { $0.language }
    }
    #endif
}

/// Where translation's status shows: a window with a toast (WindowController).
protocol PageTranslationHost: AnyObject {
    var translationWindow: NSWindow? { get }
    func showTranslationToast(_ text: String, detail: String?, action: (title: String, run: () -> Void)?, duration: Double)
}

/// Translates a batch of text segments; nil for one it couldn't.
protocol PageTextTranslating: AnyObject {
    func translate(_ texts: [String]) async throws -> [String?]
}

#if canImport(Translation)
@available(macOS 15.0, *)
private struct TranslationTaskView: View {
    let configuration: TranslationSession.Configuration
    let run: (TranslationSession) async -> Void
    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(configuration) { session in await run(session) }
    }
}

@available(macOS 15.0, *)
private final class SessionTranslator: PageTextTranslating {
    let session: TranslationSession
    init(_ session: TranslationSession) { self.session = session }
    func translate(_ texts: [String]) async throws -> [String?] {
        let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
        let responses = try await session.translations(from: requests)
        var out = [String?](repeating: nil, count: texts.count)
        for r in responses {
            if let i = r.clientIdentifier.flatMap({ Int($0) }), out.indices.contains(i) { out[i] = r.targetText }
        }
        return out
    }
}
#endif

extension WindowController: PageTranslationHost {
    var translationWindow: NSWindow? { window }
    func showTranslationToast(_ text: String, detail: String?, action: (title: String, run: () -> Void)?, duration: Double) {
        toast.show(text, palette: currentPalette, in: card.frame, duration: duration, action: action, detail: detail,
                   symbol: "translate")
    }
}
