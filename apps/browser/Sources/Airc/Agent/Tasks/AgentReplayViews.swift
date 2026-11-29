// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit
import SwiftUI

// agentreplay (agentuxreview's delight ideas #2 and #3; docs/design/agent-ux.md "Step through", "Approval picture").

/// The approval card's picture: exactly the control Airc will press, with some of the page around it, outlined in
/// amber (AgentBridge.approvalCrop, taken just before the card asked).
struct AgentApprovalCrop: View {
    let crop: AgentBridge.Crop
    /// "agentpane.approval" / "agenttask.approval": the anchors are `<prefix>.crop` and `<prefix>.crop.target`.
    let anchor: String
    var maxHeight: CGFloat = 104
    @Environment(\.aircTheme) private var theme

    var body: some View {
        let aspect = CGFloat(crop.image.width) / CGFloat(max(1, crop.image.height))
        Image(decorative: crop.image, scale: 1).resizable().interpolation(.high).aspectRatio(aspect, contentMode: .fit)
            .overlay {
                GeometryReader { g in
                    let t = crop.target
                    let r = CGRect(x: t.minX * g.size.width, y: t.minY * g.size.height, width: t.width * g.size.width, height: t.height * g.size.height)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.orange, lineWidth: 2)
                        .shadow(color: Color.orange.opacity(0.55), radius: 4)
                        .frame(width: r.width + 6, height: r.height + 6)
                        .testAnchor(anchor + ".crop.target")
                        .position(x: r.midX, y: r.midY)
                }
                .allowsHitTesting(false)
            }
            .frame(maxHeight: maxHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.surfaceBorder.color))
            .testAnchor(anchor + ".crop")
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("A picture of what Airc will press, outlined")
            .help("What Airc will press")
    }
}

// MARK: - Step through

extension AgentTaskViewModel {
    /// The task's steps as the step-through shows them (AgentReplay's rules: a page-changing step's own picture; reads
    /// and waits show the page as the step before left it; none after a secret was typed on the page).
    var replayFrames: [AgentReplay.Frame] {
        let thumbs = AgentTaskThumbs.shared
        let steps = lines.filter { $0.kind == .steps }.flatMap(\.steps).map { AgentReplay.Step(key: $0.key ?? $0.id, caption: $0.caption, host: $0.host) }
        return AgentReplay.frames(steps) { replayKeys.contains($0) || thumbs.hasStep($0) }
    }

    /// The step-through's step while it's open on this tab's task.
    var replayShown: Int? { replayTask == taskID ? replay : nil }

    /// Whether there's anything to step through (a finished run with steps).
    var canReplay: Bool { !live && lines.contains { $0.kind == .steps && !$0.steps.isEmpty } }

    /// Opens the step-through at `key`'s step (default: the first).
    func openReplay(at key: String? = nil) {
        let frames = replayFrames
        guard !frames.isEmpty else { return }
        if replayTask != taskID { replayKeys = [] }
        replayTask = taskID
        replay = key.flatMap { k in frames.firstIndex { $0.key == k } } ?? 0
        AgentCenter.shared.onEvent?("replay open \(frames.count) steps")
        AgentTaskThumbs.shared.pictureKeys(task: taskID) { [weak self] keys in
            guard let self, self.replay != nil else { return }
            if self.replayKeys != keys { self.replayKeys = keys }
        }
    }

    func closeReplay() {
        replay = nil
        AgentCenter.shared.onEvent?("replay closed")
    }

    func stepReplay(_ by: Int) {
        guard let i = replay else { return }
        let n = replayFrames.count
        let next = max(0, min(n - 1, i + by))
        if next != i { replay = next }
    }

    /// A card's "Step through" asked for this task before its view was made: opened now.
    func takePendingReplay() {
        guard let id = Self.pendingReplay, id == taskID else { return }
        Self.pendingReplay = nil
        DispatchQueue.main.async { [weak self] in self?.openReplay() }
    }
}

/// The step-through: the task's steps one at a time, each with a picture of its page and its label; ← → (or the
/// buttons, or the strip) walk them; Esc closes. Over the task view, which stays as it was.
struct AgentTaskReplay: View {
    @ObservedObject var model: AgentTaskViewModel
    @ObservedObject private var thumbs = AgentTaskThumbs.shared
    @FocusState private var focused: Bool
    @Environment(\.aircTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let frames = model.replayFrames
        let i = min(model.replay ?? 0, max(0, frames.count - 1))
        GeometryReader { g in
            let width = max(280, min(600, g.size.width - 64))
            ZStack {
                Color.black.opacity(theme.isDark ? 0.45 : 0.22).contentShape(Rectangle()).onTapGesture { model.closeReplay() }
                if !frames.isEmpty {
                    card(frames, i, width: width)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.leftArrow) { model.stepReplay(-1); return .handled }
        .onKeyPress(.rightArrow) { model.stepReplay(1); return .handled }
        .onKeyPress(.escape) { model.closeReplay(); return .handled }
        .onAppear { DispatchQueue.main.async { focused = true } }
        .onChange(of: model.replay) { _, _ in prefetch(frames) }
        .testAnchor("agenttask.replay")
    }

    private func card(_ frames: [AgentReplay.Frame], _ i: Int, width: CGFloat) -> some View {
        let f = frames[i]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "play.rectangle").font(.system(size: 12, weight: .medium)).foregroundStyle(theme.surfaceTextTertiary.color)
                Text(model.title).aircFont(AircFont.callout.weight(.semibold)).foregroundStyle(theme.surfaceText.color).lineLimit(1)
                Spacer(minLength: 8)
                Text(AgentReplay.position(i, of: frames.count)).aircFont(AircFont.caption).monospacedDigit()
                    .foregroundStyle(theme.surfaceTextTertiary.color).testAnchor("agenttask.replay.position")
                Button { model.closeReplay() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(theme.surfaceTextTertiary.color)
                .keyboardShortcut(.cancelAction).help("Close (Esc)").accessibilityLabel("Close")
                .testAnchor("agenttask.replay.close")
            }
            picture(f, width: width - 32)
                .id(f.key)
                .transition(.opacity)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                AgentTaskStepGlyph(caption: f.label, host: f.host, size: 14).frame(width: 18)
                Text(f.label).aircFont(AircFont.body).foregroundStyle(theme.surfaceText.color).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true).testAnchor("agenttask.replay.label")
                if f.carried {
                    Text("· page unchanged").aircFont(AircFont.caption).foregroundStyle(theme.surfaceTextTertiary.color)
                }
                Spacer(minLength: 0)
            }
            strip(frames, i)
            HStack(spacing: 8) {
                Button { withMotion { model.stepReplay(-1) } } label: { Label("Previous", systemImage: "chevron.left") }
                    .buttonStyle(.airc(.secondary, size: .small)).disabled(i == 0)
                    .keyboardShortcut(.leftArrow, modifiers: []).testAnchor("agenttask.replay.prev")
                Spacer()
                Text("← → to step · Esc closes").aircFont(AircFont.caption).foregroundStyle(theme.surfaceTextTertiary.color)
                Spacer()
                Button { withMotion { model.stepReplay(1) } } label: { Label("Next", systemImage: "chevron.right") }
                    .buttonStyle(.airc(.secondary, size: .small)).disabled(i == frames.count - 1)
                    .keyboardShortcut(.rightArrow, modifiers: []).testAnchor("agenttask.replay.next")
            }
        }
        .padding(16)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(theme.surface.color))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.surfaceBorder.color))
        .shadow(color: .black.opacity(theme.isDark ? 0.5 : 0.18), radius: 24, y: 8)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: f.key)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step through: \(AgentReplay.position(i, of: frames.count)), \(f.label)")
    }

    private func withMotion(_ body: () -> Void) {
        if reduceMotion { body() } else { withAnimation(.easeOut(duration: 0.16), body) }
    }

    @ViewBuilder private func picture(_ f: AgentReplay.Frame, width: CGFloat) -> some View {
        let _ = thumbs.revision
        let shot = f.picture.flatMap { thumbs.step($0, task: model.taskID) }
        ZStack {
            if let shot {
                Color.clear.overlay(alignment: .top) {
                    Image(decorative: shot.image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                }
                .clipped()
                .testAnchor("agenttask.replay.picture")
            } else if f.hidden {
                ZStack {
                    theme.tileFill.color
                    VStack(spacing: 6) {
                        Image(systemName: "eye.slash").font(.system(size: 18)).foregroundStyle(theme.surfaceTextTertiary.color)
                        Text("No picture: something private was typed on this page").aircFont(AircFont.caption)
                            .foregroundStyle(theme.surfaceTextTertiary.color).multilineTextAlignment(.center)
                    }
                    .padding(20)
                }
                .testAnchor("agenttask.replay.hidden")
            } else {
                AgentTaskSiteTile(host: f.host).testAnchor("agenttask.replay.tile")
            }
        }
        .frame(width: width, height: (width * 10 / 16).rounded())
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.surfaceBorder.color))
        .accessibilityLabel(shot == nil ? "No picture of this step" : "The page at this step")
    }

    /// One small tile per step; the shown one outlined. A click goes there.
    private func strip(_ frames: [AgentReplay.Frame], _ i: Int) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(frames.enumerated()), id: \.element.key) { n, f in
                        Button { withMotion { model.replay = n } } label: { tile(f, current: n == i) }
                            .buttonStyle(.plain).id(f.key).help(f.label).accessibilityLabel("Step \(n + 1): \(f.label)")
                            .testAnchor("agenttask.replay.strip.\(n)")
                    }
                }
                .padding(2)
            }
            .onChange(of: i) { _, n in if n < frames.count { proxy.scrollTo(frames[n].key, anchor: .center) } }
        }
        .frame(height: 38)
    }

    @ViewBuilder private func tile(_ f: AgentReplay.Frame, current: Bool) -> some View {
        let _ = thumbs.revision
        ZStack {
            theme.tileFill.color
            // Only pictures already in memory: the strip never reads the disk for every step at once.
            if let k = f.picture, let shot = thumbs.stepInMemory(k) {
                // The page's top (its header), like the cards: the middle of a short page is its bare background.
                Color.clear.overlay(alignment: .top) {
                    Image(decorative: shot.image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                }
                .clipped()
                .opacity(f.carried ? 0.55 : 1)
            } else {
                AgentTaskStepGlyph(caption: f.label, host: f.host, size: 11)
            }
        }
        .frame(width: 52, height: 32)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(current ? theme.accent.color : theme.surfaceBorder.color, lineWidth: current ? 2 : 1))
    }

    /// The shown step's neighbours are read from disk ahead (a step away from showing).
    private func prefetch(_ frames: [AgentReplay.Frame]) {
        guard let i = model.replay else { return }
        for n in [i - 1, i + 1, i + 2] where n >= 0 && n < frames.count {
            if let k = frames[n].picture { _ = thumbs.step(k, task: model.taskID) }
        }
    }
}

/// "Step through" for a finished task, on its card (over the picture) and in the task view.
struct AgentStepThroughButton: View {
    let action: () -> Void
    var compact = false
    @Environment(\.aircTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "play.rectangle").font(.system(size: 10, weight: .semibold))
                if !compact { Text("Step through").aircFont(AircFont.caption.weight(.medium)) }
            }
            .padding(.horizontal, compact ? 5 : 8).frame(height: 22)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().strokeBorder(theme.surfaceBorder.color))
            .foregroundStyle(theme.surfaceText.color)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Step through what the agent did")
        .accessibilityLabel("Step through what the agent did")
    }
}
