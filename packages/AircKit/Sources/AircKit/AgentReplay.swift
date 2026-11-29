// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import Foundation

/// Step through a task (agentreplay; docs/design/agent-ux.md, "Step through"): what the agent did, one step at a time,
/// each with a small picture of its page and the step's label. The pictures are AgentTaskPictureStore's (one per
/// page-changing step, capped per task, deleted with the task, never synced, none for a private window's task). A step
/// that doesn't change the page (reading it, waiting) shows the page as the step before left it.
public enum AgentReplay {
    /// One step of the step-through.
    public struct Frame: Equatable, Sendable {
        /// The step's picture key (its id) in the task's pictures.
        public let key: String
        /// The finished step's words: "Clicked ‘Compare’", "Typed in ‘Search’", "Opened shop.example.com".
        public let label: String
        public let host: String?
        /// The key of the picture that shows this step: its own, or (a step that leaves the page as it was) the nearest
        /// earlier one's; nil: no picture (a page-changing step whose page wasn't copied, or a hidden one).
        public let picture: String?
        /// The picture is the earlier step's (the page didn't change).
        public let carried: Bool
        /// The step typed into a password, card or code field: its page is never kept as a picture.
        public let hidden: Bool
    }

    /// A step as the task view has it: its key, its caption (live, present tense, or a record's line) and its site.
    public struct Step: Equatable, Sendable {
        public let key: String
        public let caption: String
        public let host: String?
        public init(key: String, caption: String, host: String?) {
            self.key = key
            self.caption = caption
            self.host = host
        }
    }

    /// The frames of a task's steps, in order. `hasPicture`: whether a key has a picture now (in memory or on disk).
    public static func frames(_ steps: [Step], hasPicture: (String) -> Bool) -> [Frame] {
        var out: [Frame] = []
        var last: String?
        var lastHost: String?
        var hiddenPage = false
        for s in steps {
            let changes = changesPage(s.caption)
            // A new page (an Opening step, another site) ends a hidden stretch; typing a secret starts one.
            if s.caption.hasPrefix("Opening") || (s.host != nil && lastHost != nil && s.host != lastHost) { hiddenPage = false }
            if isSensitive(s.caption) { hiddenPage = true }
            // A picture of its own means Airc judged the page safe to keep (AgentTaskThumbs.hidden: the page changed
            // since the secret was typed, e.g. the order's confirmation after the card form): it's shown.
            let own = changes && !isSensitive(s.caption) && hasPicture(s.key)
            if own { hiddenPage = false }
            let picture: String? = own ? s.key : (hiddenPage || changes ? nil : last)
            out.append(Frame(key: s.key, label: past(s.caption), host: s.host, picture: picture, carried: picture != nil && !own,
                             hidden: hiddenPage && picture == nil))
            if own { last = s.key }
            // After a change without a picture (or a secret), later reads mustn't show the page from before it.
            else if changes || hiddenPage { last = nil }
            if let h = s.host { lastHost = h }
        }
        return out
    }

    /// Whether a step can change what the page shows (it gets its own picture): clicks, typing, keys, scrolling,
    /// navigation, a saved login, a tab switch. Reading, looking, finding, waiting and history searches don't.
    public static func changesPage(_ caption: String) -> Bool {
        let unchanged = ["Read", "Looking", "Looked", "Finding", "Looked for", "Waiting", "Waited", "Searched your history", "Searching your history",
                         "Couldn't search your history", "Took a screenshot", "Working"]
        return !unchanged.contains { caption.hasPrefix($0) }
    }

    /// A step that typed into a password, card or one-time-code field (AgentRedaction's caption for it), or filled a
    /// saved login: no picture of that page is kept from it on.
    public static func isSensitive(_ caption: String) -> Bool {
        caption.hasSuffix("(hidden)") || caption.hasPrefix("Typing a password") || caption.hasPrefix("Typed a password")
            || caption.hasPrefix("Filling a saved login") || caption.hasPrefix("Filled a saved login")
    }

    /// The live caption in the past tense, for a step that's done: "Clicking ‘Pay’" → "Clicked ‘Pay’".
    public static func past(_ caption: String) -> String {
        let forms: [(String, String)] = [
            ("Opening ", "Opened "), ("Opening", "Opened"), ("Clicking", "Clicked"), ("Typing a password", "Typed a password"),
            ("Typing in ", "Typed in "), ("Typing…", "Typed"), ("Pressing ", "Pressed "), ("Scrolling", "Scrolled"),
            ("Moving the pointer", "Moved the pointer"), ("Reading the page", "Read the page"), ("Reading ", "Read "),
            ("Looking at the page", "Looked at the page"), ("Finding something on the page", "Looked for something on the page"),
            ("Filling a saved login", "Filled a saved login"), ("Waiting for the page", "Waited for the page"),
            ("Switching tabs", "Switched tabs"), ("Going back", "Went back"), ("Going forward", "Went forward"), ("Reloading", "Reloaded"),
        ]
        for (now, done) in forms where caption.hasPrefix(now) { return done + caption.dropFirst(now.count) }
        return caption
    }

    /// "Step 3 of 6".
    public static func position(_ index: Int, of count: Int) -> String { "Step \(index + 1) of \(count)" }
}
