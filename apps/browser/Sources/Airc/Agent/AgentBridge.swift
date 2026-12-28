// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircKit

/// The Airc Agent's tools (docs/design/agent.md, "Architecture"): the MCP server's own `AgentTool`s, run in process with
/// a panel session, exactly as `AgentMCP.handle` runs a `tools/call`: same profile checks and agent windows, same
/// Agents folder rows, Watch captions and Activity history, same metadata-only log line. On top: the risk probe that asks
/// the page what an acting call would hit, and the conversion of an `AgentResult` into what the model reads.
final class AgentBridge {
    static let clientKey = "airc-panel"
    static let clientName = "Airc Agent"
    /// The MCP tools the model gets, by name (1:1, same schema minus `window`). The run owns its window and profile, so
    /// the window and profile tools aren't offered; the low-level and legacy shapes neither (fewer ways around the gate).
    static let offered = ["navigate", "go_back", "go_forward", "reload", "wait_for_load", "read_page", "find_element",
                          "list_tabs", "open_tab", "select_tab", "close_tab", "fill_saved_login", "search_history", "screenshot", "zoom",
                          "left_click", "double_click", "triple_click", "left_click_drag", "mouse_move", "scroll", "type", "key", "wait"]
    private static var nextSession = 900_000

    let center: AgentCenter
    let session: AgentSession
    private(set) var windowID: Int?
    /// agentparallel: the task this run belongs to (its agent window carries it, so the main view, approvals and Stop
    /// find the right task).
    var taskID: String?

    /// `clientName`: how the run is named in the Agents folder, Watch and Activity ("Claude Code (in Airc)" when the
    /// person's own CLI runs the task; docs/design/agent-cli.md).
    init(center: AgentCenter = .shared, profileID: String, clientName: String = AgentBridge.clientName) {
        self.center = center
        AgentBridge.nextSession += 1
        session = AgentSession(id: AgentBridge.nextSession, persistent: true)
        session.client = clientName
        session.clientName = clientName
        session.clientKey = AgentBridge.clientKey
        session.via = "panel"
        session.profileID = profileID
    }

    /// The model's tool list: the MCP tools named in `offered`, in that order.
    var specs: [AgentToolSpec] {
        AgentBridge.offered.compactMap { name in
            center.tools.first { $0.name == name }.map {
                AgentToolSpec(name: $0.name, description: $0.description, schema: AgentToolSpec.strippingWindow($0.schema))
            }
        }
    }

    var window: AgentWindow? { windowID.flatMap { center.windows[$0] } }

    /// A page the person handed back (Hand back): it goes into the run's window as soon as there is one.
    var pendingHandBack: ((AgentWindow) -> Void)?

    private func applyHandBack() {
        guard let w = window, let h = pendingHandBack else { return }
        pendingHandBack = nil
        h(w)
    }

    /// Opens the run's agent window (the MCP `open_window`, same code), once.
    ///
    /// agentmainview: the window's page is the person's tab, selected in the main view of the window they asked in
    /// (AgentMainView), at that view's real size; a follow-up brings the run's page back there.
    func openWindow(_ done: @escaping (String?) -> Void) {
        if let w = window {
            w.taskID = taskID
            if pendingHandBack != nil {
                applyHandBack()
            } else if Self.followUpPageFix, w.activeTab.map({ $0.isClosed }) ?? true {
                // agentcheckfix: the window lost its last page. An answer-only run's blank tab goes when it ends
                // (AgentMainView.dropBlankPages), while a done run keeps its window. A follow-up then had no page: every
                // tool failed at once ("The window has no tab"), and a page it opened itself never reached the main
                // view. It gets a new blank page, placed like a new task's (its Today row, "Starting…").
                // As open_window: placed once the engine has prepared the page.
                w.hostsInMainView = false   // windowOpened places this first page, just as on a fresh window
                w.openTab(nil) { [weak self, weak w] _ in
                    guard let self, let w, self.window === w, w.activeTab != nil else { return done("No agent window.") }
                    AgentMainView.shared.windowOpened(w)
                    done(nil)
                }
                return
            } else {
                AgentMainView.shared.runResumed(w)
            }
            return done(nil)
        }
        session.spaceID = AgentMainView.shared.startingSpace(task: taskID) ?? session.spaceID
        center.ensureDriver()
        center.admitPanel(session)
        guard let tool = center.tools.first(where: { $0.name == "open_window" }) else { return done("Airc isn't ready.") }
        var args: [String: Any] = [:]
        if let size = AgentMainView.shared.nextViewport(task: taskID) {
            args["width"] = Int(size.width)
            args["height"] = Int(size.height)
        }
        tool.run(args, session) { [weak self] result in
            guard let self else { return }
            if result.isError { return done(Self.text(result)) }
            self.windowID = (result.structured?["window"] as? Int) ?? self.session.currentWindow
            self.window?.taskID = self.taskID
            if self.pendingHandBack != nil { self.applyHandBack() } else if let w = self.window { AgentMainView.shared.windowOpened(w) }
            done(self.windowID == nil ? "No agent window." : nil)
        }
    }

    /// Off only for an A/B of agentcheckfix's follow-up fix (test builds, AIRC_FOLLOWUP_FIX_OFF=1).
    #if AIRC_TESTING
    static var followUpPageFix = ProcessInfo.processInfo.environment["AIRC_FOLLOWUP_FIX_OFF"] != "1"
    #else
    static let followUpPageFix = true
    #endif

    /// Ends the session: its window closes (Done, or Stopped in the Agents folder).
    func end(_ how: AgentTabRow.End) {
        center.endPanel(session, how)
        windowID = nil
    }

    /// One tool call, as `tools/call` runs it: Activity began/finished, the log line, and a timeout so a page that never
    /// answers can't hold the run.
    func call(_ name: String, _ args: [String: Any], _ done: @escaping (AgentResult) -> Void) {
        guard AgentBridge.offered.contains(name), let tool = center.tools.first(where: { $0.name == name }) else {
            return done(.error("Unknown tool: \(name)."))
        }
        var a = args
        a["window"] = windowID   // the run's one window, whatever the model sent
        // agentmainview: the person scrolled the page (or its size changed) since the agent last looked: it looks again
        // before acting at a coordinate.
        if let why = AgentMainView.shared.staleLook(window, tool: name, args: a) { return done(.error(why)) }
        let main = AgentMainView.shared
        let w = window
        main.willCall(w, tool: name, args: a)
        let started = CFAbsoluteTimeGetCurrent()
        let call = AgentActivity.shared.began(name, a, session: session, center: center)
        var answered = false
        let finish: (AgentResult) -> Void = { [weak self] result in
            guard !answered else { return }
            answered = true
            main.didCall(w, tool: name, ok: !result.isError)
            if let self { self.center.logCall(name, self.session, result, (CFAbsoluteTimeGetCurrent() - started) * 1000) }
            if let call { AgentActivity.shared.finished(call, isError: result.isError) }
            done(result)
        }
        let waits = (a["duration"] as? NSNumber)?.doubleValue ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + max(60, min(300, waits) + 30)) { finish(.error("\(name) timed out: the page didn't answer.")) }
        tool.run(a, session, finish)
    }

    // MARK: The risk probe

    /// What kind of action a call is, for the gate: nil for calls that can't commit anything by themselves.
    static func gatedAction(_ name: String, _ args: [String: Any]) -> String? {
        switch name {
        case "left_click", "double_click", "triple_click": return "click"
        case "key":
            let k = (args["text"] as? String ?? "").lowercased()
            return k == "return" || k == "enter" || k == "kp_enter" || k.hasSuffix("+return") || k.hasSuffix("+enter") ? "key-submit" : nil
        case "type":
            let t = args["text"] as? String ?? ""
            return t.hasSuffix("\n") || t.hasSuffix("\r") ? "key-submit" : nil
        case "navigate", "open_tab": return "navigate"
        default: return nil
        }
    }

    /// Asks the page what the call would hit and classifies it. `done(nil, facts)`: no approval needed.
    func probe(_ name: String, _ args: [String: Any], _ done: @escaping (AgentRisk?, AgentElementFacts?) -> Void) {
        guard let action = Self.gatedAction(name, args) else { return done(nil, nil) }
        if action == "navigate" {
            let f = AgentElementFacts(pageURL: args["url"] as? String ?? "")
            return done(AgentRisk.classify(f, action: action), f)
        }
        guard let w = window, let tab = w.activeTab, !tab.isClosed else { return done(nil, nil) }
        var point = w.cursor
        if let c = args["coordinate"] as? [Any], c.count == 2, let x = (c[0] as? NSNumber)?.doubleValue, let y = (c[1] as? NSNumber)?.doubleValue {
            point = CGPoint(x: x, y: y)
        }
        let script = action == "click" ? Self.probeScript(x: point.x, y: point.y) : Self.probeScript(x: nil, y: nil)
        var answered = false
        let finish: (Any?) -> Void = { value in
            guard !answered else { return }
            answered = true
            guard let o = agentJSON(value), !o.isEmpty else {
                // No answer from the page: an acting call we can't see into is treated as unknown, not as safe, only
                // on a known payment or mail place.
                let f = AgentElementFacts(role: "button", submitsForm: true, pageURL: tab.url?.absoluteString ?? "")
                return done(AgentRisk.classify(f, action: action), f)
            }
            let f = AgentElementFacts(json: o)
            done(AgentRisk.classify(f, action: action), f)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish(nil) }
        w.driver.evaluate(tab, script, completion: finish)
    }

    /// The element under (x, y) (or the focused one), climbed to its control, and its form: facts only, never a value.
    static func probeScript(x: CGFloat?, y: CGFloat?) -> String {
        let pick = x.map { "document.elementFromPoint(\(Double($0)),\(Double(y ?? 0)))" }
            ?? "(function(){var e=document.activeElement;while(e&&e.shadowRoot&&e.shadowRoot.activeElement)e=e.shadowRoot.activeElement;return e;})()"
        return """
        (function(){var e=\(pick);if(!e)return JSON.stringify({});
        var c=e.closest('button,a[href],input,textarea,select,[role=button],[role=link],[role=menuitem],[role=textbox],[contenteditable=""],[contenteditable=true]')||e;
        function r(e){var r=e.getAttribute('role');if(r)return r.toLowerCase();var t=e.tagName.toLowerCase();if(t==='a')return'link';if(t==='button')return'button';
          if(t==='textarea'||e.isContentEditable)return'textbox';if(t==='input'){var y=(e.type||'text').toLowerCase();return(y==='submit'||y==='button'||y==='image'||y==='reset')?'button':'textbox';}return'';}
        function words(e){return[e.getAttribute('aria-label'),e.getAttribute('title'),e.getAttribute('data-tooltip'),
          (e.tagName==='INPUT'&&/^(submit|button|reset)$/i.test(e.type))?e.value:null,(e.innerText||'').slice(0,200)].filter(Boolean).join(' ').replace(/\\s+/g,' ').trim();}
        var f=c.form||c.closest('form');var t=(c.getAttribute('type')||'').toLowerCase();var tag=c.tagName.toLowerCase();
        var submits=!!f&&((tag==='button'&&(t===''||t==='submit'))||(tag==='input'&&(t==='submit'||t==='image'))||(tag==='input'&&!/^(checkbox|radio|button|reset|file)$/.test(t)&&\(x == nil ? "true" : "false")));
        var fields=[];if(f){var all=f.querySelectorAll('input,textarea,select');for(var i=0;i<all.length&&i<40;i++){var g=all[i];
          fields.push([g.getAttribute('autocomplete'),g.getAttribute('name'),g.id,g.type,g.getAttribute('placeholder'),g.getAttribute('aria-label')].filter(Boolean).join(' ').toLowerCase());}}
        function summary(c){var box=c,re=/(^|\\s)(total|gesamt|summe|totale|order total)(\\s|$)/i;
          for(var i=0;i<7&&box.parentElement;i++){box=box.parentElement;if(re.test(box.innerText||''))break;}
          var lines=(box.innerText||'').split('\\n').map(function(l){return l.replace(/\\s+/g,' ').trim();}).filter(Boolean),total='';
          for(var j=0;j<lines.length&&j<200;j++){if(/^(order )?(total|gesamt|summe|totale)\\b/i.test(lines[j])){total=lines[j];
            if(!/\\d/.test(total)&&lines[j+1]&&/\\d/.test(lines[j+1]))total+=' '+lines[j+1];break;}}
          if(!total)return '';total=total.replace(/([a-z])([€$£¥\\d])/i,'$1 $2');
          var item='',b=box.querySelectorAll('b,strong,h3,h4');
          for(var k=0;k<b.length&&k<40;k++){var x=(b[k].innerText||'').replace(/\\s+/g,' ').trim();
            if(x&&x.length<=48&&!/total|summe|gesamt/i.test(x)&&!b[k].closest('button,a,label,input,textarea,select')){item=x;break;}}
          return (item?item+' · ':'')+total;}
        return JSON.stringify({role:r(c),tag:tag,text:words(c),type:t,submits:submits,formAction:f?(f.getAttribute('action')||''):'',
          formMethod:f?(f.getAttribute('method')||'get'):'',fields:fields,url:location.href,title:document.title,summary:summary(c).slice(0,200)});})()
        """
    }

    /// agentcopy (agentuxreview #3): the visible name of what a click or typing call is about to act on, read before
    /// the input goes in (the page under the point may change after it), for the Airc Agent's own step captions
    /// ("Clicking ‘Compare’", "Typing in ‘Search’"). Names and the password flag only (AgentPageScripts.describe /
    /// focusedField), never a value; nil after 0.4 s so a slow page never holds the agent's input.
    func target(_ name: String, _ args: [String: Any], _ done: @escaping (_ label: String?, _ password: Bool) -> Void) {
        let kind = AgentActionKind.of(tool: name)
        let named = kind == .key ? (args["text"] as? String).flatMap(AgentRedaction.keyName) : nil
        guard kind == .click || kind == .type || (kind == .key && named == nil),
              let w = window, let tab = w.activeTab, !tab.isClosed else { return done(nil, false) }
        var script = AgentPageScripts.focusedField
        if kind == .click {
            var point = w.cursor
            if let c = args["coordinate"] as? [Any], c.count == 2, let x = (c[0] as? NSNumber)?.doubleValue, let y = (c[1] as? NSNumber)?.doubleValue {
                point = CGPoint(x: x, y: y)
            }
            script = AgentPageScripts.describe(x: point.x, y: point.y)
        }
        var answered = false
        let finish: (Any?) -> Void = { value in
            guard !answered else { return }
            answered = true
            let d = agentJSON(value)
            done(AgentRedaction.label(d?["name"] as? String), d?["password"] as? Bool ?? false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { finish(nil) }
        w.driver.evaluate(tab, script, completion: finish)
    }

    /// agentreplay (agentuxreview delight #2): a picture of exactly what an approved call will press, for the approval
    /// card: the control under a click's point (or, for Return in a form, the form's submit button, else the focused
    /// field), with some of the page around it. Taken right before the card asks; kept only while it does (never on
    /// disk, never logged). `target`: where the control is in the picture (0…1, top-left origin). `frame`: the control's
    /// frame in the page's own (CSS) pixels, for checks. nil when the page doesn't answer within 0.8 s, the control is
    /// mostly outside the page's view, or for an address (nothing to press).
    struct Crop: Equatable {
        let image: CGImage
        let target: CGRect
        let frame: CGRect
        static func == (a: Crop, b: Crop) -> Bool { a.image === b.image && a.target == b.target && a.frame == b.frame }
    }

    func approvalCrop(_ name: String, _ args: [String: Any], _ done: @escaping (Crop?) -> Void) {
        guard let action = Self.gatedAction(name, args), action != "navigate", let w = window, let tab = w.activeTab, !tab.isClosed else { return done(nil) }
        var point: CGPoint?
        if action == "click" {
            point = w.cursor
            if let c = args["coordinate"] as? [Any], c.count == 2, let x = (c[0] as? NSNumber)?.doubleValue, let y = (c[1] as? NSNumber)?.doubleValue {
                point = CGPoint(x: x, y: y)
            }
        }
        var answered = false
        let finish: (Crop?) -> Void = { c in
            guard !answered else { return }
            answered = true
            done(c)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { finish(nil) }
        w.driver.evaluate(tab, Self.cropScript(point)) { value in
            guard !answered, let o = agentJSON(value), let rect = Self.rect(o), let vw = (o["vw"] as? NSNumber)?.doubleValue,
                  let vh = (o["vh"] as? NSNumber)?.doubleValue, vw > 0, vh > 0, !tab.isClosed else { return finish(nil) }
            let view = CGRect(x: 0, y: 0, width: vw, height: vh)
            // Mostly off screen: a picture of the page's view wouldn't show it.
            let seen = rect.intersection(view)
            guard !seen.isNull, seen.width * seen.height >= rect.width * rect.height * 0.5 else { return finish(nil) }
            w.driver.watchFrame(tab, maxPixels: CGSize(width: 1800, height: 1200)) { picture in
                guard let picture, !answered else { return finish(nil) }
                finish(Self.crop(picture, around: rect, view: view.size))
            }
        }
    }

    /// The crop: the control with room around it (at least ~300×120 page pixels), inside the page's view, redrawn into
    /// its own small bitmap (the whole page's copy isn't kept).
    static func crop(_ picture: CGImage, around rect: CGRect, view: CGSize) -> Crop? {
        let s = CGFloat(picture.width) / view.width
        guard s > 0, rect.width >= 1, rect.height >= 1 else { return nil }
        let padX = max(56, rect.width * 0.5), padY = max(30, rect.height * 1.1)
        var area = rect.insetBy(dx: -padX, dy: -padY)
        if area.width < 300 { area = area.insetBy(dx: -(300 - area.width) / 2, dy: 0) }
        if area.height < 120 { area = area.insetBy(dx: 0, dy: -(120 - area.height) / 2) }
        // Kept inside the view: shifted first, then cut.
        if area.minX < 0 { area.origin.x = 0 }
        if area.minY < 0 { area.origin.y = 0 }
        if area.maxX > view.width { area.origin.x = max(0, view.width - area.width) }
        if area.maxY > view.height { area.origin.y = max(0, view.height - area.height) }
        area = area.intersection(CGRect(origin: .zero, size: view))
        let px = CGRect(x: area.minX * s, y: area.minY * s, width: area.width * s, height: area.height * s).integral
            .intersection(CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        guard px.width >= 8, px.height >= 8, let cut = picture.cropping(to: px), let image = AgentTaskThumbs.bitmap(cut) else { return nil }
        let target = CGRect(x: (rect.minX * s - px.minX) / px.width, y: (rect.minY * s - px.minY) / px.height,
                            width: rect.width * s / px.width, height: rect.height * s / px.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return Crop(image: image, target: target, frame: rect)
    }

    static func rect(_ o: [String: Any]) -> CGRect? {
        guard let x = (o["x"] as? NSNumber)?.doubleValue, let y = (o["y"] as? NSNumber)?.doubleValue,
              let w = (o["w"] as? NSNumber)?.doubleValue, let h = (o["h"] as? NSNumber)?.doubleValue, w > 0, h > 0 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// The frame of the control a click at `point` presses (climbed to its button or link, as the risk probe does), or,
    /// with no point (Return), the focused field's form's submit button, else the field; and the page's view size.
    static func cropScript(_ point: CGPoint?) -> String {
        let pick = point.map { "document.elementFromPoint(\(Double($0.x)),\(Double($0.y)))" }
            ?? "(function(){var e=document.activeElement;while(e&&e.shadowRoot&&e.shadowRoot.activeElement)e=e.shadowRoot.activeElement;return e;})()"
        return """
        (function(){var e=\(pick);if(!e||e===document.body||e===document.documentElement)return JSON.stringify({});
        var c=(e.closest&&e.closest('button,a[href],input,textarea,select,summary,[role=button],[role=link],[role=menuitem],[role=tab],[role=checkbox]'))||e;
        \(point == nil ? "var f=c.form||(c.closest&&c.closest('form'));var b=f&&f.querySelector('button[type=submit],button:not([type]),input[type=submit],input[type=image]');if(b)c=b;" : "")
        var r=c.getBoundingClientRect();return JSON.stringify({x:r.left,y:r.top,w:r.width,h:r.height,vw:innerWidth,vh:innerHeight});})()
        """
    }

    /// Whether the focused field is one a page marks sensitive (password, card, one-time code; AgentPageScripts' rule):
    /// what's typed there is never remembered.
    func focusIsSensitive(_ done: @escaping (Bool) -> Void) {
        guard let w = window, let tab = w.activeTab, !tab.isClosed else { return done(false) }
        let script = """
        (function(){var e=document.activeElement;while(e&&e.shadowRoot&&e.shadowRoot.activeElement)e=e.shadowRoot.activeElement;if(!e||!e.getAttribute)return false;
        var t=(e.getAttribute('type')||'').toLowerCase(),a=(e.getAttribute('autocomplete')||'').toLowerCase();
        if(t==='password'||/(^|\\s)(cc-|current-password|new-password|one-time-code)/.test(a))return true;
        var n=(e.getAttribute('name')||'')+' '+(e.id||'')+' '+(e.getAttribute('aria-label')||'')+' '+(e.getAttribute('placeholder')||'');
        return /pass(word|wd|code|phrase)?|pwd|secret|otp|totp|2fa|mfa|cvc|cvv|csc|card.?num|cc.?num|iban|ssn|\\bpin\\b/i.test(n);})()
        """
        var answered = false
        let finish: (Any?) -> Void = { v in
            guard !answered else { return }
            answered = true
            done((v as? Bool) ?? ((v as? NSNumber)?.boolValue ?? false))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { finish(nil) }
        w.driver.evaluate(tab, script, completion: finish)
    }

    // MARK: Results for the model

    /// Text and images of a result; `untrusted`: the page's own text in it (for the injection check).
    static func output(_ r: AgentResult, callID: String) -> (AgentToolOutput, untrusted: [String]) {
        var texts: [String] = []
        var images: [String] = []
        var untrusted: [String] = []
        for part in r.content {
            if part["type"] as? String == "image", let d = part["data"] as? String { images.append(d); continue }
            guard let t = part["text"] as? String else { continue }
            texts.append(t)
            if (part["_meta"] as? [String: Any])?["airc/untrusted"] as? Bool == true { untrusted.append(t) }
        }
        return (AgentToolOutput(callID: callID, texts: texts, images: images, isError: r.isError), untrusted)
    }

    static func text(_ r: AgentResult) -> String {
        r.content.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
}
