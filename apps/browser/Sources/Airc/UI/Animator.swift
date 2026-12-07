// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit
import QuartzCore

/// Q03 A/B in one binary (test builds, `AIRC_GESTURE_BASELINE=1`): interrupted motion as it was before gesturefeel. No
/// speed carried into the animation that interrupts another, one animator per `animatorSpring` call, a swipe that catches
/// a settle held to the page it caught, the floating sidebar sliding under Reduce Motion and not turning back when the
/// pointer returns. Always false in public builds.
enum MotionBaseline {
    #if AIRC_TESTING
    static let on = ProcessInfo.processInfo.environment["AIRC_GESTURE_BASELINE"] == "1"
    #else
    static let on = false
    #endif
}

/// Per-frame animations driven by the display's own refresh (120 Hz on ProMotion) through
/// NSView.displayLink. Used where the main thread must lay out every frame: Space paging, theme
/// blending, sidebar hide/show (the page reflows at each step).
final class FrameAnimator: NSObject {
    private weak var view: NSView?
    private var link: CADisplayLink?
    private var animations: [String: Animation] = [:]
    private var idleRelease: DispatchWorkItem?
    /// The vsync the last step drew for (its target timestamp), and the display's frame interval: an animation started
    /// now begins at the frame its starting value is shown in, so the first frame it draws moves exactly one frame on.
    private var lastTarget: CFTimeInterval = 0
    private var frameInterval: CFTimeInterval = 1.0 / 120

    private final class Animation {
        let tick: (Double) -> Bool   // elapsed seconds → keep running?
        var start: CFTimeInterval
        /// An animation that drew its first frame at once while the display link was idle: the elapsed time that frame
        /// showed and when it was drawn, until the link's first frame sets `start` from a real vsync (`frame(_:)`).
        var anchor: (elapsed: Double, drawnAt: CFTimeInterval)?
        let completion: (() -> Void)?
        /// The velocity (units per second) of the value handed to `update` at an elapsed time, for an animation that
        /// replaces this one to carry on from (Q03: an interrupted spring keeps its speed, it never restarts from rest).
        let velocityAt: ((Double) -> Double)?
        /// The elapsed time of the frame last applied: what's on screen now.
        var elapsed: Double = 0
        init(tick: @escaping (Double) -> Bool, velocityAt: ((Double) -> Double)?, completion: (() -> Void)?,
             start: CFTimeInterval) {
            self.tick = tick
            self.velocityAt = velocityAt
            self.completion = completion
            self.start = start
        }
    }

    init(view: NSView) {
        self.view = view
    }

    /// Runs `tick(t)` every frame until it returns false. Replaces an animation with the same key. `immediate`
    /// applies the first frame now (gestures); a spring from rest starts where it is, so it waits for the next vsync.
    func run(_ key: String, immediate: Bool = true, tick: @escaping (Double) -> Bool, completion: (() -> Void)? = nil) {
        run(key, immediate: immediate, tick: tick, velocityAt: nil, completion: completion)
    }

    private func run(_ key: String, immediate: Bool, lead: Double = 0, tick: @escaping (Double) -> Bool,
                     velocityAt: ((Double) -> Double)?, completion: (() -> Void)?) {
        let idle = link == nil || link?.isPaused == true
        let shown = startTime(replacing: animations[key] != nil)
        let a = Animation(tick: tick, velocityAt: velocityAt, completion: completion, start: shown - max(0, lead))
        animations[key] = a
        ensureLink()
        // The first frame now, for the frame it will be shown in (gestures: no frame waits for the display link).
        if immediate {
            step(now: MotionBaseline.on ? CACurrentMediaTime() : max(shown, CACurrentMediaTime()))
            // motionc: with the link idle (a finger tracked the pages, nothing animated), `shown` is a guess from the
            // last vsync this animator saw, maybe seconds ago, and was up to a frame off: the link's first frame then
            // drew the animation up to a frame further on than one frame later, a skip right after a swipe's release.
            // That frame now sets the clock so it shows exactly the frames that passed after this one.
            if idle, Self.anchorsFirstFrame, animations[key] === a { a.anchor = (a.elapsed, CACurrentMediaTime()) }
        }
    }

    /// Test builds can keep the first frame's guessed clock (`AIRC_MOTIONC_ANCHOR=0`), to compare in one binary.
    static let anchorsFirstFrame: Bool = {
        if MotionBaseline.on { return false }
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_MOTIONC_ANCHOR"] != "0"
        #else
        return true
        #endif
    }()

    func cancel(_ key: String) { animations[key] = nil }
    /// The display's frame interval as this animator last saw it (1/120 s on ProMotion).
    var frameDuration: CFTimeInterval { frameInterval }
    func isRunning(_ key: String) -> Bool { animations[key] != nil }

    /// How fast the value `key` animates is moving on screen now (units per second), or nil when nothing runs under
    /// that key. A spring, curve or glide started to replace it passes this on, so the motion bends instead of
    /// stopping dead and restarting (Q03).
    func velocity(_ key: String) -> Double? {
        guard !MotionBaseline.on, let a = animations[key], let v = a.velocityAt else { return nil }
        return v(a.elapsed)
    }

    /// A spring from `from` to `to`, starting at `velocity` (units per second). `lead`: how long ago it really began
    /// (seconds; a released swipe's spring starts as the finger's last move, a frame before the lift event), so the
    /// frame drawn now is already that far along instead of standing still for a frame.
    func spring(_ key: String, from: Double, to: Double, velocity: Double = 0, spring: Spring, lead: Double = 0,
                epsilon: Double = 0.001, update: @escaping (Double) -> Void, completion: (() -> Void)? = nil) {
        let x0 = from - to
        let v0 = velocity
        run(key, immediate: velocity != 0, lead: lead, tick: { t in
            let s = spring.state(at: t, x0: x0, v0: v0)
            let done = abs(s.x) < epsilon && abs(s.v) < epsilon * 20
            update(done ? to : to + s.x)
            return !done
        }, velocityAt: { t in spring.state(at: t, x0: x0, v0: v0).v }, completion: completion)
    }

    /// A timed curve from 0 to 1.
    func curve(_ key: String, duration: Double, easing: @escaping (Double) -> Double,
               update: @escaping (Double) -> Void, completion: (() -> Void)? = nil) {
        run(key, immediate: true, tick: { t in
            let p = duration <= 0 ? 1 : min(1, t / duration)
            update(easing(p))
            return p < 1
        }, velocityAt: { t in
            // The curve's slope by central difference, in units of `easing`'s value per second.
            guard duration > 0, t < duration else { return 0 }
            let p = t / duration, h = 0.002
            return (easing(min(1, p + h)) - easing(max(0, p - h))) / ((min(1, p + h) - max(0, p - h)) * duration)
        }, completion: completion)
    }

    /// A timed move from `from` to `to` that starts at `velocity` (units per second) and comes to rest at `to` after
    /// `duration`: the cubic Hermite with those end slopes. From rest at three times the average speed it is exactly
    /// ease-out cubic (1 − (1 − p)³, the ⌘S curve), so an interrupted ease-out carries on at the speed it had, bending
    /// round instead of snapping into reverse. `clamp` keeps it inside a range (a fraction can't pass 0 or 1).
    func glide(_ key: String, from: Double, to: Double, velocity: Double, duration: Double,
               clamp: ClosedRange<Double>? = nil, update: @escaping (Double) -> Void, completion: (() -> Void)? = nil) {
        let d = max(duration, 0.001)
        let m0 = velocity * d          // the start slope in units per unit progress
        func value(_ p: Double) -> Double {
            let p2 = p * p, p3 = p2 * p
            // h00·from + h10·m0 + h01·to (h11·m1 is 0: it ends at rest)
            let x = (2 * p3 - 3 * p2 + 1) * from + (p3 - 2 * p2 + p) * m0 + (-2 * p3 + 3 * p2) * to
            return clamp.map { min(max(x, $0.lowerBound), $0.upperBound) } ?? x
        }
        func slope(_ p: Double) -> Double {
            ((6 * p * p - 6 * p) * from + (3 * p * p - 4 * p + 1) * m0 + (-6 * p * p + 6 * p) * to) / d
        }
        run(key, immediate: velocity != 0, tick: { t in
            let p = min(1, t / d)
            update(p >= 1 ? to : value(p))
            return p < 1
        }, velocityAt: { t in t >= d ? 0 : slope(t / d) }, completion: completion)
    }

    /// When a new animation's clock starts (Q03): the vsync whose frame shows its starting value. A step already drew the
    /// coming frame (an animation this one replaces): that frame's time. Otherwise (the value was just set by a finger or
    /// is at rest) the next vsync, from the last one this animator saw. Starting at "now" instead made the first step
    /// cover nearly two frames (a skip) after the frame that showed the starting value.
    private func startTime(replacing: Bool) -> CFTimeInterval {
        let now = CACurrentMediaTime()
        if MotionBaseline.on { return now }
        // Taking over a running animation: the value it hands on is the one it drew for its last frame, even when that
        // frame's time has passed and the display link's next callback is still to come (a late frame): starting at that
        // callback's time instead drew the same value twice, a held frame.
        if replacing, lastTarget > 0, abs(now - lastTarget) < 2 * frameInterval { return lastTarget }
        if lastTarget > now, lastTarget - now < 0.05 { return lastTarget }
        guard lastTarget > 0, frameInterval > 0 else { return now }
        let frames = ((now - lastTarget) / frameInterval).rounded(.up)
        let next = lastTarget + frames * frameInterval
        return next - now < frameInterval * 1.01 ? next : now
    }

    /// The display link is made once per animator and paused when idle (making one costs ~1 ms).
    private func ensureLink() {
        if let link { link.isPaused = false; return }
        guard let view else { return }
        let l = view.displayLink(target: self, selector: #selector(frame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func frame(_ link: CADisplayLink) {
        let interval = link.targetTimestamp - link.timestamp
        if interval > 0.001, interval < 0.05 { frameInterval = interval }
        lastTarget = link.targetTimestamp
        // A first frame drawn at once is shown at the vsync after it was drawn; this frame is `n` vsyncs after that one
        // (1, or more after a late frame; 0 if it is for that same vsync), so it shows the animation `n` frames on.
        for a in animations.values {
            guard let first = a.anchor else { continue }
            a.anchor = nil
            let n = max(0, ((link.targetTimestamp - first.drawnAt) / frameInterval).rounded(.down))
            a.start = link.targetTimestamp - first.elapsed - n * frameInterval
        }
        step(now: link.targetTimestamp)
    }

    private func step(now: CFTimeInterval) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (key, a) in animations {
            a.elapsed = max(0, now - a.start)
            if !a.tick(a.elapsed) {
                if animations[key] === a { animations[key] = nil }
                a.completion?()
            }
        }
        CATransaction.commit()
        if animations.isEmpty {
            // Paused, then released after 2 s idle (the link retains its target, so it can't outlive use).
            link?.isPaused = true
            idleRelease?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.animations.isEmpty else { return }
                self.link?.invalidate()
                self.link = nil
            }
            idleRelease = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        }
    }
}

extension CALayer {
    /// Moves the layer with a Core Animation spring (runs in the render server, no main-thread work). `velocity` (points
    /// per second) is how fast it is already moving, e.g. from a spring this one interrupts (`springVelocity`); Core
    /// Animation takes it relative to the distance, along the line to the new position. Returns the animation added.
    @discardableResult
    func springPosition(from old: CGPoint, spring: Spring = Spring(AircSpring.row), velocity: CGVector = .zero,
                        beginsNow: Bool = false) -> CASpringAnimation? {
        guard old != position else { return nil }
        let a = CASpringAnimation(keyPath: "position")
        a.fromValue = NSValue(point: old)
        a.toValue = NSValue(point: position)
        a.mass = 1
        a.stiffness = spring.omega * spring.omega
        a.damping = 2 * spring.dampingRatio * spring.omega
        let dx = position.x - old.x, dy = position.y - old.y
        let d2 = dx * dx + dy * dy
        // Positive toward the new position, in distances per second.
        if d2 > 0 { a.initialVelocity = (velocity.dx * dx + velocity.dy * dy) / d2 }
        // A spring that takes over a moving layer starts its clock now, when `old` and `velocity` were read: left to
        // Core Animation it starts at the commit, a frame later on screen, and the layer would stand still for a frame.
        if velocity != .zero || beginsNow, !MotionBaseline.on {
            a.beginTime = convertTime(CACurrentMediaTime(), from: nil)
            a.fillMode = .backwards
        }
        a.duration = a.settlingDuration
        add(a, forKey: "springPosition")
        return a
    }

    /// Where a running `springPosition` spring has the layer at media time `t`, and how fast it moves it then (points,
    /// points per second); nil when none runs. Solved from the animation's own parameters, so it is exact for any frame
    /// (the presentation layer reads "now", and lags a frame or more just after a spring starts). `began`: when it was
    /// added, if Core Animation hasn't stamped its begin time yet (before the transaction commits).
    func springState(at t: CFTimeInterval = CACurrentMediaTime(), began: CFTimeInterval? = nil) -> (position: CGPoint, velocity: CGVector)? {
        guard let a = animation(forKey: "springPosition") as? CASpringAnimation,
              let from = (a.fromValue as? NSValue)?.pointValue, let to = (a.toValue as? NSValue)?.pointValue else { return nil }
        let begin = a.beginTime > 0 ? convertTime(a.beginTime, to: nil) : (began ?? t)
        let e = t - begin
        guard e < a.duration else { return (to, .zero) }
        guard e >= 0 else { return (from, .zero) }
        let mass = max(Double(a.mass), 0.0001), stiffness = Double(a.stiffness)
        let w = sqrt(stiffness / mass)
        let z = Double(a.damping) / (2 * sqrt(stiffness * mass))
        let spring = Spring(response: 2 * .pi / w, dampingRatio: z)
        // The animation runs a unit spring from 1 (at `from`) to 0 (at `to`); its initial velocity is toward `to`.
        let unit = spring.state(at: e, x0: 1, v0: -Double(a.initialVelocity))
        let dx = from.x - to.x, dy = from.y - to.y
        return (CGPoint(x: to.x + CGFloat(unit.x) * dx, y: to.y + CGFloat(unit.x) * dy),
                CGVector(dx: CGFloat(unit.v) * dx, dy: CGFloat(unit.v) * dy))
    }

    /// How fast a `springPosition` spring moves the layer on screen now (points per second), or zero when none runs.
    func springVelocity(at now: CFTimeInterval = CACurrentMediaTime(), began: CFTimeInterval? = nil) -> CGVector {
        guard !MotionBaseline.on else { return .zero }
        return springState(at: now, began: began)?.velocity ?? .zero
    }

    /// Moves the layer along a fixed curve (folder open: 200 ms ease-out), in the render server. Shares the spring's
    /// key, so either replaces the other.
    func curvePosition(from old: CGPoint, curve: AircCurve) {
        guard old != position else { return }
        let a = CABasicAnimation(keyPath: "position")
        a.fromValue = NSValue(point: old)
        a.toValue = NSValue(point: position)
        a.duration = curve.duration
        a.timingFunction = curve.timingFunction
        add(a, forKey: "springPosition")
    }

    func fade(from: Float, to: Float, duration: Double, timing: CAMediaTimingFunction = CAMediaTimingFunction(name: .easeOut)) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = to
        a.duration = duration
        a.timingFunction = timing
        opacity = to
        add(a, forKey: "fade")
    }
}

extension NSView {
    /// Sets the frame; if it moved, the layer glides there on Arc's row spring (115 ms).
    func setFrameAnimated(_ frame: NSRect, animated: Bool, spring: Spring = Spring(AircSpring.row)) {
        let oldPosition = layer?.position
        self.frame = frame
        guard animated, let layer, let oldPosition else { return }
        layer.springPosition(from: oldPosition, spring: spring)
    }
}
