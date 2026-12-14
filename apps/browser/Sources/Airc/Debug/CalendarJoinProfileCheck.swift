// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit

/// `--script caljoinprofile` (both engines, fbdec9): a meeting joins in the profile of the calendar it came from. Two
/// profiles, each with a Google Calendar Favorite whose account answered with made-up meetings (stored as the page
/// reader's answer, ServicePreviewCenter.storeAnswer; no calendar site loads), call links on loopback pages. The next
/// meeting is the work profile's; the sidebar's Join prompt shows it in the personal profile's Space too. Join there
/// (the prompt's own action), ⌃⌘J from there (the command), and the card's Join of the personal meeting from the work
/// Space each open the call in its calendar's profile; a meeting from the Mac's calendars (no profile) joins in the
/// Space it's joined from, as before. AIRC_CALJOIN_PROFILE=0 shows the old behaviour (red).
extension SnapshotRunner {
    func calendarJoinProfileScenario() {
        let center = CalendarCenter.shared
        let tag = CalendarCenter.joinsInCalendarProfile ? "" : " [fix off]"
        var server: LocalPageServer?
        var base = ""
        var work = "", personal = "", workProfile = "", personalProfile = ""
        let calendarURL = "https://calendar.google.com/calendar/u/0/r"
        var workMeeting: CalendarEvent!, personalMeeting: CalendarEvent!
        func prompt() -> CalendarPromptView? {
            c.pageView(for: c.currentSpaceID)?.layoutSubtreeIfNeeded()
            return c.pageView(for: c.currentSpaceID)?.favorites.subviews.compactMap { $0 as? CalendarPromptView }.first
        }
        func shown() -> (url: String?, profile: String) {
            (c.store.tab(c.shownTabID)?.url, c.store.profile(ofSpace: c.currentSpaceID).id)
        }
        func name(_ profile: String) -> String { profile == workProfile ? "work" : profile == personalProfile ? "personal" : "other" }
        func expectJoined(_ what: String, _ path: String, in profile: @escaping () -> String) {
            step { [self] done in
                waitUntil({ shown().url == base + path && shown().profile == profile() }, timeout: 3) {
                    let s = shown()
                    self.check(s.url == base + path && s.profile == profile(),
                               "caljoinprofile: \(what) opens the call in the \(name(profile())) profile (shown \(s.url ?? "-") in the \(name(s.profile)) profile)\(tag)")
                    done()
                }
            }
        }

        step { [self] done in
            server = LocalPageServer(pages: ["/work": "<title>Work sync call</title><h1>Work sync</h1>",
                                             "/personal": "<title>Personal call</title><h1>Personal</h1>",
                                             "/mac": "<title>Mac calendar call</title><h1>Mac</h1>"])
            server?.start { port in
                if let port { base = "http://127.0.0.1:\(port)" } else { self.check(false, "caljoinprofile: a loopback page server") }
                done()
            }
        }
        run { [self] in
            center.sourceForTesting = .pages
            work = c.currentSpaceID
            workProfile = c.store.profile(ofSpace: work).id
            do {
                let p = try c.store.createProfile(name: "Personal calendar")
                personalProfile = p.id
                personal = try c.store.createSpace(name: "Personal", profileID: p.id, after: work).id
                try favorite(calendarURL, title: "Google Calendar", icon: nil, profile: workProfile, space: work)
                try favorite(calendarURL, title: "Google Calendar", icon: nil, profile: personalProfile, space: personal)
            } catch { check(false, "caljoinprofile: setup (\(error))") }
            let now = center.now()
            workMeeting = CalendarEvent(id: "work-sync", title: "Work sync", start: now.addingTimeInterval(60), end: now.addingTimeInterval(1860),
                                        link: MeetingLink(url: URL(string: base + "/work")!, service: .meet))
            personalMeeting = CalendarEvent(id: "personal", title: "Personal call", start: now.addingTimeInterval(2400), end: now.addingTimeInterval(3600),
                                            link: MeetingLink(url: URL(string: base + "/personal")!, service: .meet))
            let previews = ServicePreviewCenter.shared
            if let a = PreviewAccount(url: calendarURL, profileID: workProfile) { previews.storeAnswer(.ready(.calendar([workMeeting])), for: a) }
            if let a = PreviewAccount(url: calendarURL, profileID: personalProfile) { previews.storeAnswer(.ready(.calendar([personalMeeting])), for: a) }
            center.setEnabled(true)
            c.switchToSpace(personal, animated: false)
            c.reloadAll(animated: false)
        }
        step { [self] done in
            waitUntil({ prompt()?.event?.title == "Work sync" }, timeout: 6) {
                let p = prompt()
                self.check(p?.event?.title == "Work sync" && p?.event?.profileID == workProfile,
                           "caljoinprofile: the personal Space's Join prompt shows the next meeting, the work calendar's (\(p?.event?.title ?? "no prompt"), from the \(p?.event?.profileID.map(name) ?? "no") profile)")
                done()
            }
        }
        // The prompt's Join (its mouseDown's action) in the personal Space.
        run { [self] in
            guard let p = prompt(), let e = p.event else { return check(false, "caljoinprofile: no prompt to join") }
            CalendarCenter.shared.join(e, spaceID: p.spaceID, controller: c)
        }
        expectJoined("the Join prompt in the personal Space", "/work") { workProfile }
        // ⌃⌘J from the personal Space (its profile has a calendar too, so that's the Space it starts from).
        run { [self] in
            c.switchToSpace(personal, animated: false)
            check(center.joinSpace(c) == personal, "caljoinprofile: ⌃⌘J from the personal Space starts there")
            CommandMenus.all.first { $0.id == "tabs.joinMeeting" }?.run(c)
        }
        expectJoined("⌃⌘J in the personal Space", "/work") { workProfile }
        run { [self] in
            check(c.store.todayRows(ofSpace: personal).compactMap(\.liveTab).allSatisfy { $0.url != base + "/work" } || !CalendarCenter.joinsInCalendarProfile,
                  "caljoinprofile: no call tab of the work meeting in the personal Space")
        }
        // The card's Join of the personal meeting, from the work Space.
        run { [self] in
            c.switchToSpace(work, animated: false)
            // The card lists the center's meetings, as the account answered them.
            guard let e = center.upcoming.first(where: { $0.title == personalMeeting.title }) else {
                return check(false, "caljoinprofile: the personal meeting is among the upcoming ones")
            }
            CalendarCenter.shared.join(e, spaceID: work, controller: c)
        }
        expectJoined("the work Space's card Join of the personal meeting", "/personal") { personalProfile }
        // The Mac's calendars belong to no profile: the Space it's joined from.
        run { [self] in
            c.switchToSpace(personal, animated: false)
            let mac = CalendarEvent(id: "mac", title: "Mac meeting", start: center.now(), end: center.now().addingTimeInterval(600),
                                    link: MeetingLink(url: URL(string: base + "/mac")!, service: .zoom))
            CalendarCenter.shared.join(mac, spaceID: personal, controller: c)
        }
        expectJoined("a Mac calendar meeting (no profile) from the personal Space", "/mac") { personalProfile }
        run { [self] in
            center.setEnabled(false)
            center.sourceForTesting = nil
            c.switchToSpace(work, animated: false)
            try? c.store.deleteSpace(personal)
            server?.stop()
            note("caljoinprofile: done")
        }
    }
}
#endif
