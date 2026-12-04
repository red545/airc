// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircKit

extension SnapshotRunner {
    func mkRoutingShots(_ demo: MarketingDemo) {
        run { [self] in
            if let studio = demo.space["studio"] {
                c.app?.settings.values.linkRules = [LinkRule(pattern: "figma.com", spaceID: studio)]
            }
            c.app?.showSettings(page: .links)
            c.app?.settingsWindow?.window.setFrameOrigin(NSPoint(x: -6000, y: 200))
        }
        wait(0.9)
        // Air Traffic Control is the page's last section, below Little Airc and Peek.
        run { [self] in mkScrollSettings(.end) }   // MarketingSettingsScroll.swift
        wait(0.5)
        run { [self] in
            guard let window = c.app?.settingsWindow?.window, let view = window.contentView,
                  let image = mkContentImage(window) else { return note("marketing: MISSING settings-links: no Settings window") }
            let (canvas, origin) = MarketingStudio.canvas(around: view.bounds.size)
            mkWrite("settings-links", canvas: canvas, dark: false, [
                MarketingStudio.Layer(image: image, frame: NSRect(origin: origin, size: view.bounds.size), dark: false, lights: mkLights(window))
            ])
            window.orderOut(nil)
        }
        // littleflow: the top of the page: links from other apps in Little Airc, local links and two apps' choices
        // (made-up: macOS's own Terminal and Mail), and the enlarge gesture.
        run { [self] in
            guard let s = c.app?.settings else { return }
            s.values.externalLinks = .littleArc
            s.values.localLinks = .recentSpace
            s.values.littleArcExpandsOnEnlarge = true
            s.values.appLinkRoutes = [AppLinkRoute(bundleID: "com.apple.Terminal", name: "Terminal", target: .recentSpace),
                                      AppLinkRoute(bundleID: "com.apple.mail", name: "Mail", target: .littleArc)]
            c.app?.showSettings(page: .links)
            c.app?.settingsWindow?.window.setFrameOrigin(NSPoint(x: -6000, y: 200))
        }
        wait(0.9)
        // The page keeps the first shot's scroll (its end): back to the top, where these rows are.
        run { [self] in mkScrollSettings(.down(0)) }
        wait(0.5)
        run { [self] in
            guard let window = c.app?.settingsWindow?.window, let view = window.contentView,
                  let image = mkContentImage(window) else { return note("marketing: MISSING settings-links-apps: no Settings window") }
            let (canvas, origin) = MarketingStudio.canvas(around: view.bounds.size)
            mkWrite("settings-links-apps", canvas: canvas, dark: false, [
                MarketingStudio.Layer(image: image, frame: NSRect(origin: origin, size: view.bounds.size), dark: false, lights: mkLights(window))
            ])
            window.orderOut(nil)
            c.app?.settings.values.appLinkRoutes = []
            c.app?.settings.values.localLinks = .asOthers
        }
    }
}
#endif
