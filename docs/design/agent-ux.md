# Airc Agent UX: the agent pane

Status: design, 2026-11-17. Replaces the UI half of docs/design/agent.md §6 (the ⌥⌘A child panel). The run loop, tools,
risk gate, memory and safety in agent.md stay. The backend that drives the person's own Claude Code or Codex is
docs/design/agent-cli.md (agentcli). Low-fi mockups: `artifacts/asideux/mockups.html` (frames M1–M6, cited below).

## 0. Why, and what we take from agent browsers

The owner (2026-11-17): our agent UX is bad; it should feel like the best agent browser, and ideally run on the
person's own Claude Code or Codex. A teardown of a leading agent browser (Aside: public site, help centre, changelogs and
a public hands-on video; details in artifacts/asideux/REPORT.md) shows a UX that works because of six things:

1. **The chat is part of the window, not a floating panel.** It sits as a card beside the page, opens from the
   toolbar or a shortcut, and keeps its state when you change tabs.
2. **Tasks live in the sidebar.** Each conversation is a sidebar row with a clear state (running, waiting for you,
   finished and unread). The pages the agent works in are grouped with it, and "Show all" opens the full list.
3. **Progress reads like a story.** Short prose from the agent, interleaved with one-line steps ("Opening …",
   "Downloading …") with the site's icon on a thin rail. The live page is a thumbnail you can click into. When done,
   the steps fold into one summary line.
4. **Waiting for you is loud, everywhere.** Approvals and questions show in the chat, as a popover on the sidebar row and
   in previews, so a task never sits idle unseen.
5. **The composer carries the controls.** Page attachment chip, @ for tabs, model picker and effort on the composer,
   and follow-ups while the agent works (send later, or interrupt now).
6. **Bring your own plan is a first-class choice.** Providers grouped as "your subscriptions", "API keys", with a
   clear Connect flow and plan usage next to the model picker.

What we don't copy: their brand, wording, art and credits/plans; voice; routines; desktop computer use. (Agent tabs
in the person's tab list: adopted 2026-11-23, §5.)

## 1. Model: tasks

A **task** is one conversation with the agent: the person's prompt, follow-ups, the agent's answers and steps, its
approvals, and the agent pages it used. (agent.md's `AgentRun` becomes one run *inside* a task; a follow-up starts the
next run in the same task.)

```
AgentTask
  id, title (editable), createdAt, updatedAt
  spaceID + profileID   – where it was started; it acts in that profile
  provider              – .claudeCode | .codex | .apiAnthropic | .apiOpenAI (+ model, level)
  status                – .draft | .running | .waitingApproval | .waitingAnswer | .takenOver
                          | .paused(reason) | .done | .stopped | .failed(reason)
  unread                – finished/changed since the person last looked
  items[]               – .prompt | .text | .steps(group) | .approval | .question | .warning | .memory | .error
  pages[]               – agent windows (AgentWindow ids) it opened, with title + host
  backendSession        – opaque resume handle from the backend (Claude Code session id, Codex thread id)
```

- **Store:** `<data folder>/Agent/Tasks/<id>.json`, metadata and text only (no screenshots, no page text, no keys);
  file 0600. Same never-stored rules as AgentLog. Delete removes the file and closes its agent windows.
  agentrecall (2026-11-21): the card and "Opened …" step pictures are small JPEGs in `Agent/Tasks/Pictures/<id>/`
  (≤ 96 KB each, ≤ 24 per task, ≤ 24 MB in all, oldest tasks first), never for a private window, deleted with the task;
  a history search's result rows (title, cleaned address, where) are kept with its step.
- **History recall:** the Airc Agent's `search_history` tool (AircKit AgentRecall) searches the task's profile's history
  (the Command Bar's index) and its open/pinned tabs and Favorites; read-only, no approval (like `read_page`), never
  another profile, unavailable for a private window, not offered to outside apps.
- **Title:** the first prompt cut to ~48 characters at a word boundary. No extra model call. Double-click to rename.
- **Several at once (agentparallel, 2026-11-25):** up to `maxParallel` tasks run at the same time (Settings › AI › Agent,
  default 3, 0 = no limit; more start as **Queued**, record status `.queued`, and start in order when one ends). Each task
  is its own `AgentRunCenter` (conversation, model connection or CLI process with its own MCP socket, agent window,
  approval, Stop), kept by `AgentTaskCenter` (Agent/AgentTaskCenter.swift); the recorder, the step timeline and the card
  pictures follow each run. An API key shared by several tasks can hit the provider's rate limit: a 429/503/529 answer
  waits (Retry-After, else 2 s doubling to 60 s, with jitter) and sends the same turn again; only 12 in a row without one
  answer end the task (a no-progress guard, not a time limit).
- **Private windows:** no tasks, no pane (unchanged).

## 2. Entry points

| Where | What it does |
|---|---|
| **⌥⌘A** (View › Airc Agent) | Toggle the pane in this window; opening focuses the composer. If a task is shown, it stays. |
| **⇧⌥⌘A** (View › New Agent Task) | Open the pane on a new, empty task (check ShortcutCenter for collisions first). |
| Toolbar ✦ button (sidebar top row, next to the address field) | Same as ⌥⌘A. Hidden while the pane is open. |
| **Command Bar** "Ask Airc to …" (M6) | For prompts (askai's rule). ↩ opens the pane and starts the task; **⌥↩** starts it in the background (only a sidebar row appears). Shown whenever any provider is ready (cached flag, Perf `cb.agentrow`). |
| **Sidebar Agents folder** `⊕` | New task in the pane. Clicking a task row opens it in the pane (§7). |
| Page context menu "Ask Airc about this page" / selection "Ask Airc about this" | New task with the page (or selection quote) attached. |
| Later (phase 3): Little Airc | A compact pane in Little Airc for asking from anywhere; same task store. |

## 3. The pane

**Placement (M1).** A card in the window's content area, on the side away from the sidebar (sidebar left → pane right;
sidebar right → pane left). Same corner radius, shadow and 8 pt gap as the web content card and split-view cards, so
it reads as part of the window (Arc's split view look), not a panel floating over it. Width 400 pt default, 340–560
(and at most 45 % of the content width); drag the inner edge, double-click it to reset; width remembered per window.
Below 900 pt window width the pane overlays the content card (same card, with a shadow) instead of squeezing the page.
Full-screen and the sidebar's hidden mode keep the pane. Open/closed and the shown task are per **window and Space**:
switching Space shows that Space's last pane state (Arc keeps per-Space state the same way); switching tabs never
changes it. Done (agentpanescope): each Space of a window keeps the task its pane showed last and the field's text; a
Space with none (or whose task was let go) shows the empty new-task state. Tasks run on whichever Space shows them; ✎ New,
a task row or card, ⌘T Ask and "needs you" (which switches to the task's Space first) act in the Space they're used in.
When the pane opens or takes a task, its field has the keys and keeps them for 2 s: a page that takes them back without
the person acting (a late WebKit refocus) gives them back, at most 3 times; a click, a shortcut, Tab/Return/Esc, another
tab in the main view or anything other than the page taking the keys ends that.

**Expand (⤢).** Shows the task in the content area as a full tab-like view (transcript centred at 720 pt, live pages as
cards on the right). For long reading; the pane closes while expanded. ⤢ again or Esc returns.

**Header (44 pt).** Task title (editable), then icon buttons: History ◷ (opens all tasks, §7), New ✎ (⇧⌥⌘A), Expand ⤢,
Close ✕ (⌥⌘A). The header shows the Space's icon when the task belongs to another Space than the one shown (rare;
§7).

**Live page card (M1).** Since agentmainview (§5) only while the person looks at another tab than the agent's (the
main view shows the page otherwise); clicking it brings the page back into the main view. While a task runs or waits
and the page is away, the top of the transcript holds a card with the agent's current page: the same source `AgentWatchView` uses (`AgentPageDriver.liveLayer`, the engine's own output with no copies,
else `watchFrame` copies), scaled to the pane width − 24 pt at 16:10, with the agent's cursor dot. Caption row (28 pt): site
icon, "Site · Page — current step", **Take over**. Clicking the picture opens **Watch** in the content area (existing).
⌃ collapses it to the caption strip (remembered). Several pages: the card shows the one acted on last; a "2 pages ▾"
menu switches. Hosting runs only while the pane is visible and the window is on screen; if hosting isn't available
(engine or OS), the frame copies run at most 2 per second here. Hidden after the task ends (the pages stay as chips in the answer).

**Transcript.** Bottom-anchored, lazy list (SwiftUI `List`/`LazyVStack` in an `NSHostingView`; keep row views cheap).
Items:
- **Prompt:** right-aligned bubble (chip colour), with attachments as chips above it.
- **Agent text:** plain, Markdown (bold, lists, links, tables, code); streams at most every 50 ms (agent.md).
  Links open a normal tab in the current Space.
- **Steps group (M1):** one row per tool call, 22 pt, 12 pt secondary text, 16 pt site icon on a 1 pt vertical rail.
  Caption from `AgentRedaction` (the Watch captions: "Opening shop.example.com", "Typing in ‘Search’", "Signing in
  with your saved login", "Reading ‘Your orders’"). The running step shimmers (Reduce Motion: static bullet).
  Consecutive reads collapse ("Read 3 pages"). Thinking shows only as the shimmer on "Thinking…" while nothing else
  streams; thinking text is never shown.
- **Long runs (agentpolish, agentuxreview #9):** while a run works, a group the agent has written a sentence after is
  finished and folds into one line ("▸ 6 steps · Clicked ‘Compare’"; groups of 1–2 rows stay open); the running group
  shows its last 3 rows under "▸ 9 earlier steps". The transcript follows the newest step (a short spring; Reduce Motion:
  a jump) only while the person is at its bottom: scrolling up stops it (a fold or new step changing the content's
  height never counts as scrolling), and a **↓ pill** at the bottom names what's new (the running step, "Waiting for
  your OK", "Answer") and goes back down. The person's own message always goes back to the bottom. Approval, question
  and setup cards sit outside the transcript, above the composer, so they're always in view. The live page card shows
  only its caption strip when the conversation is shorter than 560 pt.
- **Receipt (agentpolish, agentuxreview delight #1):** a finished run that had an allowed approval (pay, send, post,
  delete, account) leads its answer with a card: "✓ Paid · site", the facts its answer names (order/booking number,
  total, delivery or other date; `AircKit.AgentReceipt`, parsed from the answer only, never from the page again), the
  task's card picture of the page it ended on (latest run only), **Open page** (the task's tab, else a new tab) and
  **Copy**. No receipt when the answer says it failed or the step was declined.
- **Done summary (M3 C):** when a run ends, its step groups fold into one line "▸ Done in 2m 14s · 18 steps · 3 sites"
  (or "Stopped after …"); click to expand. Pages used appear as **site chips** in the answer; a chip opens that agent
  page as a normal tab in the current Space.
- **Approval card (§6), question card (§6), warning line** ("The page asked the agent to: …", agent.md),
  **memory line** ("Remembered in sites.md: … Undo", agent.md §5), **error banner** (§9).
- **Footer actions** under the last answer: Copy, Open pages, and (Claude Code/Codex) "Continue in Terminal" in ⋯.

**Composer (bottom, M1/M3 A).** 2–8 lines, grows with text. Placeholder "Ask Airc to…" (new task) / "Reply…" (done) /
"Tell it something while it works…" (running) / "Or tell it what to change…" (approval pending).
- **Chips row** inside the field: the current page attached by default when the pane opens from a normal page (title +
  host, ✕ removes; kept per tab while drafting); `@` lists this Space's tabs to attach; pasted long text becomes a
  file chip. An attached page is read once at send time (`read_page` on that tab, fenced as untrusted page content,
  same rules as agent.md) and its URL is given; the agent acts on its own copy in its agent window.
- **Controls row:** provider pill "Claude Code · Opus 5.5 ⌄" (§8 menu, M3 F; with an API key it also lists that
  provider's models), level pill "Quick ⌄ / Thorough" (effort only, no step limit; agent.md §4; per-provider effort
  mapping is agentcli's), elapsed + steps while running, and the round **Send ↑** button, which becomes **Stop ■** while
  running. In the Ask chips (⌘T Ask, the task view), "This Mac" and "Asks first" are plain labels with tooltips, not
  menus (agentpolish, agentuxreview #13): they state facts and offer no choice.
- **Keys:** ↩ send, ⇧↩ newline, ↑ in an empty field recalls the last prompt, Esc blurs (Esc twice while running =
  Stop), ⌘. Stop. While running: ↩ sends the text **at the next step** (delivered at the next turn boundary, no
  interruption; shown as a pending bubble you can edit or remove until it's delivered); **⌘↩ interrupts** (stops the
  current turn at once, then sends). Hint under the field: "↩ send at the next step · ⌘↩ interrupt".
  *Built (agentflow):* `AgentRunCenter.pendingNotes` (AgentRun.swift). API keys: the notes go into the user message that
  carries the step's tool results (`addToolResults` note), or, when the turn was the final answer, as one more user turn.
  Claude Code and Codex: appended as a text block to the next tool call's MCP answer; after the CLI's last tool call, as
  its next turn in the same session. Each note becomes the person's own line (`AgentStep.midRun`: it doesn't start a new
  run of the transcript). Stop keeps undelivered notes ("Sends with your next message"); the next prompt sends them first,
  as their own lines, never glued onto the prompt. The pane's bubble: dashed outline, "Sends at the next step", ✎ (back
  into the field) and ✕; the task view lists them above its composer. The hint reads "↩ sends at the next step · ⌘↩
  now" and shows only with text in the field; Send ↑ sits beside ■ then.
- Drafts survive closing the pane and switching tabs.

**Empty states.**
- *Connected, new task (M3 A):* ✦ mark, "What should Airc do?", one line on what it does and that it asks before
  paying, sending, posting or deleting; three suggestions from the current page by static rules (summarize, find X on
  this site, compare), no model call.
- *Nothing connected (M3 B):* "Connect your AI" with the three provider rows (§8), best option first. Typing still
  works; Send keeps the text and opens the top row's Set up.
- *No page (new tab page, Easel, PDFs):* no page chip, generic suggestions.

## 4. Live progress outside the pane

- **Sidebar row** (§7) shows state glyph + title + the current step as its second line ("Adding ‘Oat milk’ to the cart").
- **Dock:** badge with the number of tasks waiting for the person; nothing for running ones (calm).
- **Notifications** (only when no Airc window is key or the task's window is hidden): "Task done: <title>" and
  "<title> needs your OK". Uses the notification permission Airc already has; never in test builds (no prompts).
- **Watch** (existing) gets the task title as its heading and the same Take over / Stop.

## 5. Agent pages: in the main view (owner decision 2026-11-23, agentmainview)

The owner: "Why are we not using the normal viewport but a random one for the agent?" The Airc Agent's pages are now
**real tabs in the person's window** (Agent/AgentMainView.swift); outside apps (MCP clients) keep their off-screen agent
windows and Watch, unchanged.

- **Start** (✦, ⌥⌘A, ⌘T Ask, the task view's composer): the task's page opens as a new Today tab of the current Space (its
  profile; else that profile's first Space), selected, titled with the page, full size and live. The pane opens beside it.
  A task about the page the person is on ("this page", "this form", "summarise…", with the page chip attached) works in
  that very tab. A follow-up or Continue goes on in the same tab, also after a Stop (agentflow: the stopped run's tab is
  kept in `released` until the next agent window opens, when the follow-up is asked in that tab's window and Space).
  A task that only answered leaves no tab (its blank page goes when it ends); its follow-up gets a new page, placed as a
  new task's (agentcheckfix: `AgentBridge.openWindow`; before, its steps all failed at once in a window with no page).
- **Opening a task** (its row, a Recent tasks card, ⌘T, All tasks' rows go to the task view in that tab): while the
  task's page is a tab of the window (`AgentMainView.taskTab`), that tab with the pane on the task; otherwise its task
  view in the Space's one ✦ `airc://agents` tab (reused, never a second).
- **Glow and bar** (Agent/AgentMainViewChrome.swift): over the page inside the card's rounded clip (no layout shift), an
  inner glow in the Space's accent (breathing only while a tool call runs; Reduce Motion: static), a 34 pt capsule bar at
  the bottom, 12 pt above the card's edge ("Airc Agent is using this tab · Take over · Stop"; "… is waiting for your OK";
  after Take over a compact pill "✦ Hand back ■" whose tooltip says "You're using this tab · … waits"), and a pulse where
  the agent clicks. Light and dark follow the Space's theme. agentpolish (agentuxreview #12): the bar was centred at the
  top, over the site's own header (nav, search, sign-in, cookie bars), which the person needs after Take over; the page
  never moves or resizes for it. The "Take over to use this page" hint shows just above the bar. The agent's "needs your
  OK / needs you" toasts come in at the bottom of the card too, just above the bar's place
  (`AgentMainChromeView.toastContainer`).
- **Input:** while the agent drives, a shield over the page takes the person's clicks and typing ("Take over to use this
  page"); menu shortcuts still work. Scrolls pass to the page; the agent's next coordinate action is then refused until
  it looks again (screenshot, zoom, read_page, find_element), and the same after a size change. The agent's own input
  goes to the page through the engine (DevTools input; WebKit events handed to the web view), never through the shield.
- **Real viewport:** the agent's screenshots and coordinates are the page view's real size (AgentWindow.size follows the
  hosted page); a new run's agent window starts at the main view's size.
- **Switching away:** the page parks in the run's agent window (off screen, kept visible as Watch's pages are, at the same
  size), so the agent keeps going and the pane's live card shows it; the Today row follows its title. Picking the row,
  the card, Take over or "needs you" moves the same page back (no reload). Several agent tabs: each is a Today tab; only
  the selected one is in the main view. A Space switch parks it at its own Space's size (agentparkclick): the new
  Space's layout (its pane open or closed) resizes the page before the switch hides it, and a park at that size made
  the page come back at another size than the agent's last look, so its next click was refused as a stale look.
- **The asked Space:** a task's page goes to the Space it was asked in. When the window has left that Space before
  the agent window opens (asked, then ⌥⌘→ at once), the page is a parked row there and the window stays where it is;
  tabs the agent opens later go next to its page, in that page's Space (agentparallel `askswitch`).
- **The new tab's name:** until the first page has a title of its own, the row says the task's name, shown or parked
  (the row prefers a shown page's live title, which is "about:blank" in Chromium then; agentmain `blankask` reads the
  drawn row).
- **Idle rest (agentparkcpu):** a page in an agent window (parked, or an outside app's) that no tool call, agent input,
  Watch or card copy has needed for 5 s goes back to the engine's own behaviour for a window off screen: no frames, no
  rAF (WebKit: occlusion detection on again; Chromium: focus emulation off; then the window's occlusion is re-read).
  Every tool call (a `wait` for its whole duration), input, copy and a live card or Watch on screen wakes it first, so
  the agent's steps take as long as before. A page in the person's window is never rested. Three parked animating
  pages: WebKit app 7.9 % + pages 12.5 % → 0.06 % + 0.08 %; Chromium helpers 40.8 % → 0.2 % (AgentIdleRest.swift).
- **Several tasks (agentparallel):** every task has its own Today tab(s). Only the shown tab is in the main view; the
  others are parked live in their own runs' agent windows. The glow, bar and shield over a page belong to that page's task
  (AgentMainView.shownRun), and the bar's Take over / Stop / Hand back act on it and open the pane on it. Where a run
  starts, its parked page, its take-over and its "released" tab are per task (keyed by the run's task id, which its agent
  window carries). A task started in the background (⌘T ⌥↩) gets a Today row, parked, never selected; no start, step,
  approval or end selects a tab in another window, makes another window key or switches a Space by itself.
- **End:** Stop, or a new task: the tabs stay the person's ordinary tabs. Closing the agent's tab stops the task. The
  agent closing a tab it opened closes that tab; it never closes the person's own tab.
- The agent window remains the tools' container (tab ids, list_tabs) and the parking place.

## 6. Approvals, questions, takeover, stop

**Approval (M2).** The risk gate (agent.md §3) is unchanged and runs inside Airc for every backend: Claude Code and
Codex reach pages only through the Airc MCP tools, so the same `AgentRisk` check pauses the call. The request shows:
1. pinned **above the composer** (never scrolls away): "✋ Send on mail.example.com?", one line on what and where, the
   relevant text quoted when it's a message ("To: Ada · ‘Friday 12:30 works…’"), **Deny** and **Allow once**;
2. inline in the transcript after it's answered ("Allowed: Send on mail.example.com" / "Denied …");
3. as a **popover on the task's sidebar row** when the pane is closed or shows another task (arrow to the row; Open
   task / Deny / Allow once), opened once when the request arrives if the window is key, otherwise the row pulses once
   and keeps the ✋ glyph;
4. in **Watch** (existing mirror).
One answer clears all (of that request: each waiting task has its own request, item, card and row popover; an answer
goes only to its own task, and AgentAttention lands each "needs you" in its own task's window and pane). Nothing is pre-selected when the request appears (agentux3: a "needs you" click is the person
choosing to answer, so it lands with Allow once as the default button: Return allows once, Esc denies; see
Agent/AgentAttention.swift for every entry point). Esc = Deny; ⌘↩ = Allow once only while the card has focus (it takes
focus when it appears if the composer is empty). Typing in the composer and sending = Deny plus that text, sent at
once ("Not like that: …"). 5 minutes unanswered = Deny (agent.md), but the task then waits ("Denied after 5 minutes.
Tell it how to go on.") instead of failing.

**Approval picture (agentreplay, agentuxreview delight #2).** Before the card asks, `AgentBridge.approvalCrop` reads
the frame of exactly what the call will press (the control under a click's point, climbed to its button or link as the
risk probe does; for Return in a form, the form's submit button, else the focused field) and the page's view size in one
evaluate, copies the agent's page (`watchFrame`, both engines), and crops the control with room around it (≥ ~300×120
page pixels, kept inside the view) into its own small bitmap. The card shows it above its words (agentcopy's sentence and
summary are unchanged) with the control outlined in amber. 0.8 s at most (else the card asks without it); nothing for an
address or a control mostly outside the view. It lives only on the request (`AgentApprovalRequest.crop`): never on disk,
never logged; the log line says only its size and how long it took.

**Backend permission prompts.** Claude Code / Codex asking to run their own tools (shell, file edits) must not happen:
agentcli restricts them to the Airc MCP tools. If a backend still sends a permission request, it's auto-denied and
logged as a warning line; the person is never asked about tools Airc doesn't control.

**Questions.** When the agent asks the person something (a plain-text question at the end of a run, or a backend
"ask the user" request), the task goes to `.waitingAnswer`, the row shows "Needs your answer", and the composer
placeholder reads "Answer…". Choice questions show as buttons above the composer (fixed choices only, plus "Something
else…" which focuses the field).

**Sign-in steps.** Saved logins: `fill_saved_login` as today. MFA, passkeys and CAPTCHAs: the task waits with "Needs
you on account.example.com: a sign-in code" and **Open page** (= take over, below).

**Take over (M3 D).** From the bar on the page, the live card, Watch or the row's menu. Since agentmainview the page
already is the person's tab: it stays where it is (brought into the main view if parked), the shield goes, and the task
pauses ("You have the page"); Hand back goes on in the same tab, where it is. The pane shows a banner with **Hand back**
and **Stop task**. Hand back returns the page to the agent window and continues with "The person used the page; read
it again before continuing", plus anything typed. Closing the taken-over tab = Stop. (Agent windows can move pages to
a normal window today; the reverse move is new and needs a small change on both engines' tab-move code.)

**Stop.** Stop ■, Esc Esc, ⌘., the row's ⋯ › Stop, Watch's Stop. Stops at once (the backend kills or interrupts its
turn), keeps everything done so far, and the task stays open for a follow-up ("Stopped by you").

**Step through (agentreplay, agentuxreview delight #3).** A finished task's steps one at a time, each with a picture of
its page and its label in the past tense ("Clicked ‘Compare’"), over the task view (▶ on a run's header, **Step through**
under the answer, or on hover of its Recent tasks card, which opens the task view with it). ← → / Previous / Next / the
strip of small pictures walk it; Esc closes. Pictures: `AgentTaskThumbs` copies the page as the next step starts (the
next step's input waits for its target lookup, so the copy is asked for first; the model's thinking in between lets the
page settle), once per page-changing step (click, type, key, scroll, drag, tab, a saved login); Opening steps keep their
1.6 s copy, and the run's end copies the last one with the card. Reads, looks, finds, waits and history searches keep
none and show the step before's (AgentReplay.frames, "page unchanged"); a change without a picture never shows an older
one. Typed secrets: from a step typed into a password, card or code field (AgentRedaction's "(hidden)" caption) or a
filled saved login, nothing of that page is copied (steps or card) until the agent opens another page; the step-through
says "No picture: something private was typed on this page". Bounds: the store's caps (24 per task, the oldest steps
first, 96 KB each, 24 MB in all), deleted with the task, never synced, nothing for a private window's task (it has no
record); in memory at most 30 step pictures (≤ 720×450, ~1.3 MB decoded each), the oldest dropped first and read back
from disk when shown; the strip draws only pictures already in memory. Nothing runs while no agent works.

## 7. Sidebar and history

**Agents folder (M1, M2).** The existing folder above the Space bar (it hides when empty). Rows, top to bottom:
waiting for you, running, finished-unread, then the 3 most recent other tasks of this Space; then external apps'
sessions (agentrows' titled rows); then **Show all**. Row = 30 pt (44 with the second line):

| State | Glyph (leading) | Second line |
|---|---|---|
| running | small spinner | current step |
| waiting for OK / answer | ✋ (amber) | "Waiting for your OK" / "Needs your answer" |
| taken over | hand-off glyph | "You have the page" |
| done, unread | blue dot | first line of the answer, ≤ 40 chars |
| done, seen / stopped | provider icon (✦ for the pane, app icon for external apps) | none |
| failed / paused | ! (red) | short reason ("Plan limit until 18:00") |

Click: open the task in the pane (external-app rows open Watch, as today). Disclosure ▸ shows the task's pages (§5).
Context menu: Rename, Stop, Archive, Delete…, Copy answer. Drag a row to reorder is not offered (state order wins).
Finished pane tasks leave the folder 5 minutes after they were seen (agentrows' setting) and stay in history; running
or waiting ones never leave.

**All tasks (M5).** "Show all" or ◷ opens `airc://agents` as a tab: search, status chips (Running, Waiting, Done,
Stopped), Space filter (This Space / All), one table for pane tasks and external apps' sessions (the existing Activity
data), with Archive and Delete. Opening a pane task from here shows it in the pane of the current window (switching to
its Space if it belongs to another one). Settings › Agents › Activity keeps the audit view (every tool call and
approval) and links here.

**Spaces.** A task belongs to the Space it was started in and acts in that Space's profile. The Agents folder of a
Space lists that Space's tasks plus external apps using its profile.

## 8. Providers: your plan or your key

**The four choices**, in this order everywhere (pane menu, first-run card, Settings › AI › Agent):

| Shown as | Subtitle | Backend (agentcli) |
|---|---|---|
| **Claude Code** | "Your Claude plan" | the person's `claude` CLI, headless, stream-json |
| **Codex** | "Your ChatGPT plan" | the person's `codex` CLI, `app-server` JSON-RPC |
| **Anthropic API key** | "Billed to your key" | existing Messages API client |
| **OpenAI API key** | "Billed to your key" | existing Responses API client |

Default: the first that is ready, in that order. Per task, the pill can switch provider for the *next* run (the
transcript stays; the new backend gets the conversation as context).

**Provider menu (M3 F).** Groups "Your plans" and "API keys"; each row shows status and the model. Not-ready rows
stay listed with their fix ("Sign in…", "Install…", "Add a key…"). Model submenu per provider (the backend's model
list: Codex `model/list`, Claude Code's documented aliases; API providers from `AgentModels`). Plan usage when the
backend reports it ("62 % left this week", Codex `account/rateLimits/read`; Claude Code when it exposes it). ⌃1–⌃4
pick while the menu is open. "Manage in Settings…".

**Detection.** On opening the pane or Settings (never on launch, never per keystroke), agentcli checks each CLI and
reports one of: `notInstalled`, `tooOld(version, minimum)`, `needsSignIn(version)`, `ready(version, planLabel?)`,
`broken(message)`. Search order: the login shell's PATH, then `~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin`,
`/usr/local/bin`, npm's global bin. The found path is shown in Settings (with `~`), never sent anywhere. Cache the
result; Re-check button.

**Connect flow (M4).** Airc never asks for, sees or stores a Claude or ChatGPT password or token: the CLI signs in with
its own flow and keeps its own credentials.
- *Not installed:* **Install…** opens the vendor's install page in a new tab and offers Copy for the documented install
  command. "Check again" (and an automatic re-check when Airc becomes active).
- *Needs sign-in:* **Sign in…**. Claude Code: Airc writes a one-time `.command` file that runs the CLI's own login
  command (today `claude auth login`; agentcli confirms) and opens it in Terminal (the existing "Hand to Claude Code"
  path: no Apple Events, no Automation prompt). Codex: agentcli starts the app-server's `account/login/start` and Airc
  opens the returned sign-in URL in a normal tab (the CLI listens on its own loopback port). Then a sheet "Waiting for
  Claude Code to finish signing in…" polls status every 3 s for up to 10 minutes, with Cancel.
- *Too old:* says which version is needed and how to update (link + copy command).
- *Ready:* "Signed in · <plan label if reported> · version". ⋯: Use as default, Sign out (runs the CLI's logout after a
  confirm), Show logs.
- *API key:* the existing key field, Test and model picker (agent.md §2), moved into the same list.

**Plan wording.** The subtitles say whose plan pays. Under the providers: "Claude Code and Codex run on this Mac with
your own sign-in. Airc gives them only its browser tools; your tasks and the pages they read go to that provider under
your plan's terms." This replaces "Hand to Claude Desktop / Claude Code" in the pane (§10).

## 9. Errors and limits (M3 E)

Every error keeps the task, says what happened in one sentence, and offers the next step. Banner at the top of the
transcript (red outline), task status `.failed`/`.paused`, row glyph !.

| Case | Message | Actions |
|---|---|---|
| Plan limit (backend reports reset time) | "Your Claude plan's limit is reached. It resets at 18:00." | Use <other ready provider> instead · Continue at 18:00 (auto-resume, cancellable) |
| Signed out / token revoked | "Claude Code is signed out." | Sign in… · Use … instead |
| CLI missing or crashed | "Codex stopped unexpectedly (exit 1)." | Try again · Show logs · Use … instead |
| Network / provider 5xx | retried once silently (agent.md), then "Couldn't reach Anthropic." | Try again |
| The person's own step cap (Settings › AI › Agent › Stop after; off by default) | "Stopped after 25 steps, the limit you set in Settings › AI › Agent. Continue gives it 25 more." (calm, not red) | Continue (N more steps) |
| Refusal | "The model declined this task." | Rephrase (focus composer) |
| Site in the never-use list | "Stopped at bank.example.com: on your list of sites the agent never uses." | Open Settings |

## 10. What changes from today

- The child `NSPanel` (`Agent/Panel/AgentPanel.swift`) becomes the in-window pane card; its SwiftUI content is reused
  where it fits (approval card, memory lines, live partial line).
- "Connect your AI" + "Hand to Claude Desktop / Claude Code" become the provider list (§8). Handing to Claude
  Desktop stays only in Settings › Agents (connector setup), not in the pane.
- `AgentRunCenter` (one run) becomes `AgentTaskCenter` (many tasks, each with runs); approvals keyed by task. Done
  (agentparallel): one `AgentRunCenter` per task, `AgentTaskCenter` keeps them (finished ones too, up to 8, for
  follow-ups); the pane shows one task per window and Space (its ✎ New makes an empty one and leaves the running ones alone; the
per-Space memory since agentpanescope).
- The Agents folder's "Airc Agent · site" rows become task rows (§7), with pages as children; agentrows' work on
  external-app rows (no row until a real action, titles, auto-close) applies unchanged.
- The Command Bar row shows for any ready provider, not only with an API key.

## 11. Build notes (both engines)

- Everything here is native AppKit + SwiftUI and engine-independent. The only engine-touching parts are the live page
  (existing Watch hosting) and Take over / Hand back (moving a tab between an agent window and a normal window; reuse
  the tab-move code both engines already use for "Move to window").
- Pane container: an `NSView` card in the window's content stack next to the web content card (same layout code as
  split view), hosting an `NSHostingView`. No new window, so no focus or Space issues (the old panel's child-window
  problems go away).
- Cost when closed: none (no hosting view, no timers). While open and idle: no timers. While running: transcript
  updates ≤ 20 Hz, live card hosting only while visible. Perf sections `agentpane.open`, `agentpane.stream`.
- Accessibility: the transcript is a VoiceOver list; each step row reads "Step: Opening shop.example.com"; the
  approval card is announced (`NSAccessibility.post(.announcementRequested)`) and is a focus target; all icon buttons
  have labels and tooltips with shortcuts.
- Light/dark and the window's tint: use the sidebar/content materials and existing colour tokens; amber only for
  waiting, red only for errors, the accent for the unread dot and primary buttons.

## 12. Backend contract (for agentcli)

The pane needs these from every backend (API, Claude Code, Codex), as one Swift event stream per run:

- `text(delta)`, `thinking` (on/off, no text), `step(started: tool, args) / step(finished: result summary, error?)`
  (Airc MCP calls are observed in Airc itself, so captions come from AgentRedaction, not the backend);
- `approvalNeeded` comes from Airc's risk gate, not the backend; the backend's tool call simply blocks until answered;
- `question(text, choices?)`, `usage(tokens?, planRemaining?, resetsAt?)`, `ended(.done | .stopped | .failed(kind,
  message, resetsAt?))`, `resumeHandle(String)`;
- commands: `start(prompt, attachments, model, level)`, `send(text, mode: .nextStep | .interrupt)`, `stop()`,
  `resume(handle)`; `status()` for detection (§8) and `login()`/`logout()`.

## 13. Phases

1. **Pane + providers** (with agentcli): pane card, transcript with steps and done summary, composer with page chip,
   provider pill, Quick/Thorough, Stop, approval pinned above the composer, first-run and connect flow, errors, the
   Command Bar row for any provider. Task store, one task per window at a time.
2. **Tasks in the sidebar:** task rows with states, page child rows, row approval popover, `airc://agents`, several
   tasks at once, Take over / Hand back, Dock badge and notifications.
3. **Polish:** send-at-next-step / interrupt, @ tab mentions, questions with choices, Expand view, Little Airc
   compact pane, "Continue in Terminal".

## 14. Tests

- `--script agentpane` (test builds, both engines), with agentcli's fake `claude` / `codex` executables and
  `FakeModelServer`: open/close/resize/persist per Space; first-run states for each detection result (fake CLIs that
  report not installed / too old / signed out / ready); a task streams text and steps, done summary folds; approval in
  pane, row popover and Watch (one answer clears all; Esc denies; nothing pre-selected); Stop in each place; take over
  then hand back; plan-limit error with "Use … instead"; Command Bar ⌥↩ background start; task file holds no secret
  (fixture key and fixture page password absent). Real driver clicks for buttons; no Terminal launch in tests (the
  `.command` path is checked by its file content).
- Snapshots for the marketing set: pane running (M1), approval (M2), first-run (M3 B), sidebar with task rows.
- `--script agentreplay` (agentreplay, both engines, real input): a 9-step task on a fixture whose colour changes with
  each page-changing step: 7 own pictures of the right colour, none for the wait and the read, ≤ the caps on disk and in
  memory; Step through from the task view (real click), → through every step with its label and picture (real keys), →
  at the end stays, ← back, Esc closes; from a Recent tasks card (hover + click); a typed password: no step or card
  picture of that page in memory or on disk, the step-through says why; the approval card's crop: its frame equals the
  Pay button's (read separately), the button's colour inside the outline and the page's around it, the on-screen
  outline within 2 pt of the button in the picture, in the pane and the task view; idle CPU before and after.
- AircKit unit tests: task store encode/decode and the never-stored rules, title shortening, row ordering by state.
- `--script agentparallel` (agentparallel, both engines, real input; `AIRC_AGENTPARALLEL_ONLY=three,stop,approvals,
  windows,idle,queue,ratelimit`): FakeModelServer scripts per task (a marker in each prompt), one tally page per task;
  three tasks at once in one window (own runs, windows, Today tabs, rows, records; overlapping calls; each page counts
  only its own clicks; no Space change, window stays key); Stop on one task's bar leaves the others running; two
  approvals at once routed to their own tasks; two windows of two profiles at once; CPU and memory with three parked;
  the queue past the limit (`AIRC_AGENT_MAX_PARALLEL=2`); a 429 waits and goes on. Opt-in (agentparkcpu,
  `AIRC_AGENTPARALLEL_ONLY=parkcpu` with `AIRC_PARKCPU_TASKS=1|3`, or `parkstep`; run with `AIRC_KEEP_OCCLUSION=1`, as
  test launches otherwise switch Chromium's occlusion off): parked-task CPU (app, engine processes, our pages) with the
  idle rest off and on in alternating rounds, resting pages draw no frames and wake on a tool call, the pane's card
  keeps its page live; the agent's looks after an idle wait, rest off vs on.
  Opt-in (agentpanescope, `AIRC_AGENTPARALLEL_ONLY=spaces,panefocus`, real input): two Spaces of one window with a task
  each, switched back and forth with ⌥⌘→/⌥⌘← (each Space's pane shows its own task or the empty state, open/closed and the
  field's text per Space, ✎ New, a row pick, ⌘T Ask and ⌥↩ stay in their Space, a new window starts empty, every task
  finishes with its own answer and page counts); the field gets the keys back from a page that refocuses right after
  the pane opened, a page that keeps refocusing wins after 3 tries, and a real click on the page keeps the keys there.
