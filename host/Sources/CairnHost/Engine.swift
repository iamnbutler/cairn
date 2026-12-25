import CairnFrame
import Foundation

/// A decoded frame and what it accounts for.
public struct Published: Sendable {
    public let frame: Frame
    /// Increases by one per published frame.
    public let version: Int
    /// Every event `send` numbered at or below this has been stepped into this frame.
    public let throughSeq: UInt64
    /// The oldest input time (`hostNow()` base) among the events this frame was the first to
    /// include, if any.
    public let inputTime: Double?
}

/// Owns the app on a thread of its own (the Lean thread). Other threads only enqueue events and
/// read the latest published frame. Only the two explicit waits block on Lean.
///
/// The Lean thread loops: wait for events (or the frame's `wake` deadline), take the whole
/// queue, put the time in front of it (`Event.clock`, docs/effects.md), encode it, `step`,
/// `frame`, decode, publish, and hand the frame's requests and subscription commands to the
/// `World`. Events arriving while Lean is busy form the next batch. The queue can
/// grow if processing retained samples costs more than the interval between them.
/// Consecutive bare hover moves keep the last position unless one ends a press.
/// Scrolls stay in order because Lean picks a target and clamps its offset for each event.
public final class Engine: @unchecked Sendable {
    // Only native explicit ranges computed from outstanding predictions
    // need a snapshot. The string shares storage with the shadow until
    // AppKit's next edit. No field comparisons under the admission lock.
    private final class RangeBasis {
        let field: FieldState?
        let through: UInt64

        init(_ field: FieldState?, through: UInt64) {
            self.field = field
            self.through = through
        }

        func matches(_ input: TextInput?) -> Bool {
            guard let field, let input else { return false }
            return field.control == input.control && field.secure == input.secure &&
                field.text.utf8.elementsEqual(input.text.utf8)
        }
    }

    private struct Pending {
        var event: DocumentEvent
        var entry: Bool
        var seq: UInt64
        var time: Double
        var basis: RangeBasis?
    }

    private let cond = NSCondition()
    private var queue: [Pending] = []
    private var nextSeq: UInt64 = 1
    private var lastRange: UInt64 = 0
    private var restartedAt: UInt64 = 0 // owner thread only
    private var latestPublished: Published?
    /// Startup and wake steps can replace the frame without accepting a new sequence.
    private var advancingClock = false
    private var effects: [(Effect, ClipboardCopy?)] = []
    private var copies: [UInt64: ClipboardCopy] = [:]
    private var blocked: Set<UInt64> = []
    private var unpresented: [(version: Int, time: Double)] = []
    private enum Phase { case ready, running, stopping, stopped }
    private var phase = Phase.ready
    private var terminalFailure: SessionFailure?
    private var accepting: Bool { phase == .ready || phase == .running }
    /// Keep each restart in sequence until the old World has reset. While one is pending,
    /// callbacks from the old state must not enter the queue behind it.
    private var restarts: [(size: Size, scalePercent: UInt32, seq: UInt64)] = []

    enum CloseOrigin: Sendable { case application, window }
    // Set by the host before start. Detached runs record .quit for the driver.
    var recordQuit = false
    var onClose: (@MainActor @Sendable (CloseOrigin) -> Void)?

    // Protected by cond. An attempt is a sequence barrier, never a cached verdict.
    // Restart invalidates it on admission and blocks new attempts until reset.
    private var closeAttempt: (seq: UInt64, origin: CloseOrigin, refused: Bool)?
    private var closeCommitted = false
    private var needsCloseStep: Bool { (closeAttempt?.seq ?? 0) > through }

    /// A native close needs a synchronous veto. A fresh attempt after terminal
    /// failure can exit as an unprotected fallback.
    func shouldClose(_ origin: CloseOrigin) -> Bool {
        cond.lock()
        defer { cond.unlock() }
        guard document == nil else { return false }
        guard accepting else { return !closeCommitted }
        guard let latestPublished else {
            // Startup teardown wins the same lock as first publication. A blocked
            // start can return later, but cannot publish, boot or dispatch effects.
            endSession()
            return true
        }
        guard latestPublished.frame.closeDecision != nil else { return true }
        requestClose(origin)
        return false
    }

    private func requestClose(_ origin: CloseOrigin) {
        guard closeAttempt == nil, restarts.isEmpty else { return }
        closeAttempt = (nextSeq, origin, false)
        nextSeq += 1
        cond.broadcast()
    }

    /// Called only by the owner at publication. Admission and commit cannot cross.
    private func resolveClose(_ decision: CloseDecision) -> CloseOrigin? {
        guard let attempt = closeAttempt, attempt.seq <= through else { return nil }
        if attempt.refused { closeAttempt = nil; return nil }
        switch decision {
        case .wait: break
        case .decline: closeAttempt = nil
        case .accept:
            guard through == nextSeq - 1, restarts.isEmpty, !wakeDue else { return nil }
            closeCommitted = true
            endSession()
            return attempt.origin
        }
        return nil
    }

    /// A strict dispatch timer for the latest frame's `wake` (monotonic ms), when to send a
    /// clock event with no other input: `NSCondition.wait(until:)` runs about 7 ms late on
    /// a 100 ms wait (timer coalescing), a strict timer about 0.1 ms (bench/effects.md).
    private var wakeTimer: DispatchSourceTimer?
    private var wakeDue = false
    /// Bumped by every `scheduleWake`: a timer's handler that was already on its way when its
    /// timer was replaced or cancelled finds a newer generation and does nothing (`cancel` stops
    /// only handlers not yet started).
    private var wakeGen = 0
    private let wakeQueue = DispatchQueue(label: "cairn.wake", qos: .userInteractive)
    /// The sequence number the latest frame accounts for.
    private var through: UInt64 = 0

    /// Runs requests and subscriptions for the app.
    public let world: World
    /// Whether batches start with the time. Swift-only test cores turn it off.
    private let sendsClock: Bool
    /// Whether the debug socket's driver holds the clock (`holdClock`): the host then sends no
    /// time of its own and arms no wake, and time moves only with the `.clock` events the
    /// driver sends (docs/conformance.md, "Hooks").
    private var clockHeld = false

    private let makeCore: (() -> AppCore)?
    private let initialSize: Size
    private let initialScale: UInt32

    public let stats = LatencyStats()

    var isDocument: Bool { document != nil }

    /// Legacy opt-in tracing only. Document events can contain private data.
    static let logEvents = ProcessInfo.processInfo.environment["CAIRN_LOG_EVENTS"] != nil

    /// Called on the Lean thread after each publish. Keep it short: hop to another queue.
    public var onPublish: (@Sendable (Published) -> Void)?

    /// - Parameter makeCore: builds the app; called on the Lean thread, so a Lean app's runtime
    ///   initialization happens there and the main thread never calls Lean at all.
    public init(size: Size, scalePercent: UInt32, world: World = World(), clock: Bool = true,
                makeCore: @escaping () -> AppCore) {
        self.makeCore = makeCore
        self.initialSize = size
        self.initialScale = scalePercent
        self.world = world
        self.sendsClock = clock
        world.send = { [weak self] es in _ = self?.enqueue(es, time: hostNow(), fromWorld: true) }
    }

    // A document never starts a legacy core or restarts in place. Its
    // bootstrap (including the first clock) is itself publication one.
    private var document: (app: LeanApp, id: UInt64, limits: DocumentLimits, seed: DocumentBootstrap)?
    var onDocument: (@MainActor @Sendable (DocumentFrame, Published) -> Void)?
    var onDocumentFault: (@MainActor @Sendable () -> Void)?
    var onDocumentStopped: (@MainActor @Sendable () -> Void)?
    var onRefusal: (@MainActor @Sendable () -> Void)?
    private var staged: (attempt: DocumentAttempt, barrier: UInt64)?
    private var vote: DocumentVote?

    init(size: Size, scalePercent: UInt32, world: World, app: LeanApp,
         id: UInt64, limits: DocumentLimits, seed: DocumentBootstrap) {
        self.initialSize = size
        self.initialScale = scalePercent
        self.world = world
        self.sendsClock = true
        self.makeCore = nil
        document = (app, id, limits, seed)
        world.send = { [weak self] es in _ = self?.enqueue(es, time: hostNow(), fromWorld: true) }
    }

    public func start() {
        cond.lock()
        guard phase == .ready else { cond.unlock(); return }
        phase = .running
        cond.unlock()
        let t = Thread { [self] in run() }
        t.name = "cairn.lean"
        t.qualityOfService = .userInteractive
        t.stackSize = 64 << 20  // Lean recursion on deep trees
        t.start()
    }

    /// Asynchronous and final. An already committed publication may finish delivery.
    public func stop() {
        cond.lock()
        if accepting { endSession() }
        cond.unlock()
    }

    /// Called with cond locked. Wake readers before any potentially blocking cleanup.
    private func endSession() {
        phase = phase == .ready ? .stopped : .stopping
        scheduleWake(nil)
        wakeDue = false
        queue.removeAll()
        restarts.removeAll()
        closeAttempt = nil
        // Main still owes every published UI effect on a successful close.
        if !closeCommitted { effects.removeAll(); cancelCopies() }
        cond.broadcast()
    }

    /// Socket acknowledgements require a live engine even when the requested
    /// sequence was already published. Includes the pre-start queueing period.
    var acceptsInput: Bool {
        cond.lock()
        defer { cond.unlock() }
        return accepting
    }

    /// The first failed operation, retained after cleanup. A normal stop leaves this nil.
    public var failure: SessionFailure? {
        cond.lock()
        defer { cond.unlock() }
        return terminalFailure
    }

    /// Wait for owner-thread close and World reset. For tests and tools, never the Lean thread.
    public func waitUntilStopped(timeout: Double = 5) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        cond.lock()
        defer { cond.unlock() }
        while phase != .stopped {
            if !cond.wait(until: deadline) { return phase == .stopped }
        }
        return true
    }

    /// Enqueues events and returns the sequence number of the last one (or of the last event
    /// sent, if `events` is empty). After stop or failure a nonempty send returns
    /// `lastSeq + 1`, which cannot be published. Never blocks on Lean.
    @discardableResult
    public func send(_ events: [Event], time: Double = hostNow()) -> UInt64 {
        enqueue(events, time: time, fromWorld: false)
    }

    /// AppKit can announce entry on mouse-up as well as ordinary motion.
    /// Classify this hint in queue order, never by sampling global button state.
    func entered(_ point: Point, time: Double) {
        _ = enqueue([.pointerMove(point)], time: time, fromWorld: false, entry: true)
    }

    func sendReplacement(_ event: Event, basedOn field: FieldState?, through: UInt64, time: Double) -> UInt64 {
        enqueue([event], time: time, fromWorld: false, basis: RangeBasis(field, through: through))
    }

    private func enqueue(_ events: [Event], time: Double, fromWorld: Bool, entry: Bool = false,
                         basis: RangeBasis? = nil) -> UInt64 {
        if Self.logEvents && !isDocument { for e in events { FileHandle.standardError.write("cairn event: \(e)\n".data(using: .utf8)!) } }
        cond.lock()
        defer { cond.unlock() }
        return enqueueLocked(events, time: time, fromWorld: fromWorld, entry: entry, basis: basis)
    }

    /// AX synthesizes pointer events from a particular applied frame. Admit and
    /// enqueue in one critical section, without waiting for Lean or the World.
    func sendAccessibility(_ events: [Event], shown: Published) -> UInt64? {
        let time = hostNow()
        cond.lock()
        defer { cond.unlock() }
        guard phase == .running, accepting, !advancingClock, !wakeDue,
              shown.version == latestPublished?.version, shown.throughSeq == nextSeq - 1 else { return nil }
        if !clockHeld, let wake = shown.frame.wake, wake <= HostClock.monoMs() { return nil }
        return enqueueLocked(events, time: time, fromWorld: false, entry: false)
    }

    private func enqueueLocked(_ events: [Event], time: Double, fromWorld: Bool, entry: Bool,
                               basis: RangeBasis? = nil) -> UInt64 {
        guard !events.isEmpty else { return nextSeq - 1 }
        guard accepting, !fromWorld || restarts.isEmpty else { return nextSeq }
        for e in events {
            let seq = nextSeq
            nextSeq += 1
            if case .subEvent = e, var last = queue.last, last.seq > (restarts.last?.seq ?? 0),
               case let .input(previous) = last.event, let merged = Self.coalesce(previous, e) {
                last.event = .input(merged)
                last.seq = seq
                queue[queue.count - 1] = last  // keeps the older time: latency counts from it
            } else {
                if basis != nil { lastRange = seq }
                queue.append(Pending(event: .input(e), entry: entry, seq: seq, time: time, basis: basis))
            }
        }
        cond.broadcast()  // test waiters share the condition
        return nextSeq - 1
    }

    /// The event that replaces `a` followed by `b`, when the pair can be merged.
    static func coalesce(_ a: Event, _ b: Event) -> Event? {
        switch (a, b) {
        case (.pointerMove, .pointerMove(let p)): return .pointerMove(p)
        // Ticks (and file changes) Lean has not caught up with say no more than one. Audio and
        // key events carry data and are never merged.
        case let (.subEvent(a, e0), .subEvent(b, e1)) where a == b && e0 == e1 && e1.isSignal:
            return .subEvent(id: b, e1)
        default: return nil
        }
    }

    /// Starts the app again from its initial state at `size` and `scalePercent`, after every event
    /// already sent. Returns the sequence number the restarted frame accounts for. For the debug
    /// socket (docs/conformance.md): each conformance sequence starts from a fresh state without
    /// relaunching the app. After stop or failure returns `lastSeq + 1` like a rejected send.
    public func restart(size: Size, scalePercent: UInt32) -> UInt64 {
        cond.lock()
        defer { cond.unlock() }
        guard accepting else { return nextSeq }
        if document != nil {
            // A new owner needs a fresh bootstrap, lease table and id.
            refuseDocumentInput()
            return nextSeq
        }
        let seq = nextSeq
        nextSeq += 1
        closeAttempt = nil
        cancelCopies()
        restarts.append((size, scalePercent, seq))
        cond.broadcast()
        return seq
    }

    /// Last successful publication, including after failure. Safe from any thread.
    public var latest: Published? {
        cond.lock()
        defer { cond.unlock() }
        return latestPublished
    }

    /// The highest accepted sequence, including restarts and close barriers.
    /// After stop or failure, nonempty sends and
    /// restarts return lastSeq + 1 without queuing or advancing it.
    public var lastSeq: UInt64 {
        cond.lock()
        defer { cond.unlock() }
        return nextSeq - 1
    }

    /// Takes effects in publication order. A guarded live quit stays out of this
    /// queue, even if its attempt is later declined or invalidated.
    public func takeEffects() -> [Effect] {
        let (effects, copies) = takeDelivery()
        for copy in copies { DispatchQueue.main.async { copy.finish() } }
        return effects.map { $0.0 }
    }

    func takeDelivery() -> ([(Effect, ClipboardCopy?)], [ClipboardCopy]) {
        cond.lock()
        defer { cond.unlock() }
        let e = effects
        effects.removeAll()
        let ready = copies.keys.filter { $0 <= through }
        return (e, ready.compactMap { copies.removeValue(forKey: $0) })
    }

    /// Returns the latest publication covering `seq`, or nil on timeout or when stop
    /// or failure makes that publication impossible. Tests and tools only.
    public func wait(through seq: UInt64, timeout: Double = 5) -> Published? {
        let deadline = Date(timeIntervalSinceNow: timeout)
        cond.lock()
        defer { cond.unlock() }
        while (latestPublished?.throughSeq ?? 0) < seq || latestPublished == nil {
            guard accepting, cond.wait(until: deadline) else { return nil }
        }
        return latestPublished
    }

    /// The render thread reports that `version` reached the screen at `time`. Records
    /// input → present for it and every earlier version that was never drawn on its own.
    public func presented(version: Int, at time: Double) {
        cond.lock()
        var done: [Double] = []
        unpresented.removeAll { v in
            if v.version <= version { done.append(v.time); return true }
            return false
        }
        cond.unlock()
        for t in done { stats.record(.inputToPresent, ms: (time - t) * 1000) }
    }

    /// From now on the host sends no clock and arms no wake: the caller (the debug socket's
    /// driver) sends every `.clock` event, so a conformance run's time is the model's.
    public func holdClock() {
        cond.lock()
        defer { cond.unlock() }
        guard document == nil else { return }
        clockHeld = true
        scheduleWake(nil)
        wakeDue = false  // a wake that fired before the hold would be a batch with no events
    }

    // Lean thread only. Wait for the initial frame (including after restart) to
    // know which wrapped events share the window's pointer. Preserve every move
    // while held: only Lean can decide whether an excursion and return is a drag.
    private var primaryDown = false

    /// A batch with the time in front, unless the clock is held. `held` is read under `cond`
    /// when the batch is taken, so a batch taken before `holdClock` keeps its clock.
    private func timed(_ batch: [Pending], held: Bool, window: UInt32?) -> [Event] {
        ordered(batch[...], held: held, window: window).compactMap {
            if case .input(let event) = $0 { return event }
            return nil
        }
    }

    private func ordered(_ batch: ArraySlice<Pending>, held: Bool, window: UInt32?) -> [DocumentEvent] {
        var events: [DocumentEvent] = sendsClock && !held ? [.input(.clock(HostClock.now()))] : []
        for item in batch {
            if let basis = item.basis, basis.through < restartedAt || !basis.matches(latest?.frame.textInput) {
                // This isolated sequence still publishes a frame. Main can
                // reconcile and waiters can advance, without applying a
                // replacement to a different field or Unicode spelling.
                cond.lock()
                if isDocument { refuseDocumentInput() }
                else { closeAttempt?.refused = true }
                cond.unlock()
                continue
            }
            // Entry alone is neither held motion nor evidence of a lost up.
            // The next real sample, release or hover will supply the position.
            if item.entry && primaryDown { continue }
            guard case .input(var event) = item.event else { events.append(item.event); continue }
            let local: Event
            if case let .surface(place, inner) = event, place == window { local = inner }
            else { local = event }
            switch local {
            case .pointerHover(let point):
                // With no hold the two bare motions are equivalent. Keep the
                // legacy click triple and coalesce only then. A hover ending
                // a hold must survive between its last sample and any next down.
                if !primaryDown, case .pointerHover = event { event = .pointerMove(point) }
                primaryDown = false
            case .pointerDown(_, .primary, _, _): primaryDown = true
            case .pointerUp(_, .primary, _), .windowFocus(false): primaryDown = false
            default: break
            }
            if !primaryDown, case .pointerMove = event, case let .input(last) = events.last,
               let merged = Self.coalesce(last, event) {
                events[events.count - 1] = .input(merged)
            } else {
                events.append(.input(event))
            }
        }
        return events
    }

    private var shouldBoot: Bool {
        cond.lock()
        defer { cond.unlock() }
        advancingClock = phase == .running && sendsClock && !clockHeld
        return advancingClock
    }

    /// Waits for input, a restart or a stop, or the wake deadline (then returns with nothing
    /// queued). Called with `cond` locked.
    private func waitForInput() {
        while phase == .running && restarts.isEmpty {
            if let first = queue.first {
                if !blocked.contains(first.seq) { break }
            } else if wakeDue || needsCloseStep { break }
            cond.wait()
        }
        wakeDue = false
    }

    #if DEBUG
    /// Synchronize the close test with actual wake admission while publication is paused.
    func waitForPendingWake(timeout: Double) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        cond.lock()
        defer { cond.unlock() }
        while !wakeDue && accepting {
            if !cond.wait(until: deadline) { break }
        }
        return wakeDue
    }
    #endif

    /// Arms the wake timer for `w` (monotonic ms), or disarms it. Called with `cond` locked.
    /// The timer runs on uptime, which never gets ahead of the monotonic clock, so it never
    /// fires before `w`; after a sleep it fires late and the clock it sends is simply later.
    private func scheduleWake(_ w: UInt64?) {
        wakeTimer?.cancel()
        wakeTimer = nil
        wakeGen &+= 1
        guard let w else { return }
        let gen = wakeGen
        let now = HostClock.monoMs()
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: wakeQueue)
        t.schedule(deadline: .now() + .milliseconds(Int(min(w > now ? w - now : 0, 1 << 40))),
                   leeway: .nanoseconds(0))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.cond.lock()
            guard self.wakeGen == gen else { self.cond.unlock(); return }
            self.wakeDue = true
            self.cond.broadcast()
            self.cond.unlock()
        }
        wakeTimer = t
        t.resume()
    }

    private func run() {
        let core = makeCore?()
        let session = document.map { DocumentSession(app: $0.app, id: $0.id, limits: $0.limits) }
        do {
            if let document, let session {
                let first = try session.open(size: initialSize, scalePercent: initialScale,
                                              bootstrap: document.seed, clock: HostClock.now())
                try driveDocument(session, first)
            } else if let core {
                try drive(core)
            }
        } catch {
            let failure = error as? SessionFailure ?? .frame
            cond.lock()
            terminalFailure = failure
            endSession()
            cond.unlock()
            if let onDocumentFault { DispatchQueue.main.async { onDocumentFault() } }
            FileHandle.standardError.write(Data("cairn: session failed (\(failure))\n".utf8))
        }
        core?.close()
        session?.close()
        // Replies call send under World's lock. Never hold cond across reset.
        world.reset()
        cond.lock()
        phase = .stopped
        cond.broadcast()
        cond.unlock()
        if let onDocumentStopped { DispatchQueue.main.async { onDocumentStopped() } }
    }

    private func drive(_ core: AppCore) throws {
        core.start(size: initialSize, scalePercent: initialScale)
        guard acceptsInput else { return }
        try publish(core, throughSeq: 0, inputTime: nil, stepMs: 0)
        if shouldBoot {  // the app hears the time and runs its init effects
            core.step([.clock(HostClock.now())])
            try publish(core, throughSeq: 0, inputTime: nil, stepMs: 0)
        }
        while true {
            cond.lock()
            waitForInput()
            guard phase == .running else { cond.unlock(); return }
            // Drain through at most one restart. A later start must never mask an
            // error opening or reading an earlier one.
            var end = inputBoundary ?? queue.endIndex
            if restarts.count > 1 {
                end = min(end, queue.firstIndex { $0.seq > restarts[1].seq } ?? queue.endIndex)
            }
            // A split before a pre-restart edit must not advance through
            // the restart first. A post-restart range needs its new frame.
            let restart = restarts.first.flatMap { r in
                end < queue.count && queue[end].seq < r.seq ? nil : r
            }
            if restart != nil { scheduleWake(nil) }
            let batch: [Pending]
            if end == queue.endIndex {
                batch = queue
                queue.removeAll(keepingCapacity: true)
            } else {
                batch = Array(queue[..<end])
                queue.removeFirst(end)
            }
            // Snapshot the barrier with the batch. An attempt arriving during a
            // step (even a clock-only one) must wait for another step.
            let barrier = needsCloseStep && queue.isEmpty ? closeAttempt?.seq : nil
            let lastThrough = through
            let held = clockHeld
            advancingClock = batch.isEmpty && restart == nil && barrier == nil && !held
            let window = latestPublished?.frame.surfaces.first { $0.kind == .window }?.place
            cond.unlock()
            // A wake taken as the clock was held: no clock to send, so nothing for Lean to hear.
            if batch.isEmpty && restart == nil && barrier == nil && held { continue }

            if let r = restart {
                // Events sent before the restart run first; those sent after it run on the new state.
                let before = batch.filter { $0.seq < r.seq }, after = batch.filter { $0.seq > r.seq }
                // Validate even the intermediate frames. Otherwise start can erase a failed
                // step, or a step can run against an unreadable initial state.
                if !before.isEmpty {
                    core.step(timed(before, held: held, window: window))
                    _ = try core.frame()
                }
                world.reset()
                cond.lock()
                guard phase == .running else { cond.unlock(); return }
                restarts.removeFirst()
                restartedAt = r.seq
                cond.unlock()
                core.close()
                primaryDown = false
                core.start(size: r.size, scalePercent: r.scalePercent)
                // Held, the app boots on the driver's first clock, as the model does: no empty batch.
                if !(held && after.isEmpty) {
                    let fresh = try core.frame().surfaces.first { $0.kind == .window }?.place
                    core.step(timed(after, held: held, window: fresh))
                }
                try publish(core, throughSeq: after.last?.seq ?? r.seq, inputTime: nil, stepMs: 0)
                continue
            }

            let t0 = hostNow()
            core.step(timed(batch, held: held, window: window))
            let stepMs = (hostNow() - t0) * 1000
            let covered = max(batch.last?.seq ?? lastThrough, barrier ?? 0)
            try publish(core, throughSeq: covered, inputTime: batch.map(\.time).min(), stepMs: stepMs)
        }
    }

    private var version = 0

    private func publish(_ core: AppCore, throughSeq: UInt64, inputTime: Double?, stepMs: Double) throws {
        let t0 = hostNow()
        let frame = try core.frame()
        try publish(frame, document: nil, throughSeq: throughSeq, inputTime: inputTime,
                    stepMs: stepMs + (hostNow() - t0) * 1000)
    }

    private func publish(_ frame: Frame, document: DocumentFrame?, throughSeq: UInt64,
                         inputTime: Double?, stepMs: Double) throws {
        let t1 = hostNow()
        stats.record(.lean, ms: stepMs)
        if let inputTime { stats.record(.inputToFrame, ms: (t1 - inputTime) * 1000) }
        version += 1
        let p = Published(frame: frame, version: version, throughSeq: throughSeq, inputTime: inputTime)
        world.drawing(frame)
        cond.lock()
        guard phase == .running else { cond.unlock(); return }
        if let previous = latestPublished,
           (previous.frame.closeDecision == nil) != (frame.closeDecision == nil) {
            cond.unlock()
            throw SessionFailure.frame
        }
        advancingClock = document == nil && latestPublished == nil && sendsClock && !clockHeld
        vote = document?.vote
        latestPublished = p
        let copy = copies.first { through < $0.key && $0.key <= throughSeq }?.value
        through = throughSeq
        // A guarded live quit must never land in the cross-frame UI effect pool.
        // Even its own frame doesn't cover the barrier it creates here.
        let guarded = frame.closeDecision != nil && !recordQuit
        for effect in frame.effects {
            if guarded && effect == .quit {
                requestClose(.application)
            } else if case .setClipboard = effect, !restarts.isEmpty {
                continue
            } else {
                effects.append((effect, copy))
            }
        }
        let committed = frame.closeDecision.flatMap(resolveClose)
        if committed == nil { scheduleWake(clockHeld ? nil : frame.wake) }
        if let inputTime { unpresented.append((version, inputTime)) }
        if unpresented.count > 256 { unpresented.removeFirst(unpresented.count - 256) }
        cond.broadcast()
        cond.unlock()
        world.run(frame.effects, frame.subs)
        if let document, let onDocument {
            DispatchQueue.main.async { onDocument(document, p) }
        }
        onPublish?(p)
        if let committed, let onClose {
            DispatchQueue.main.async { onClose(committed) }
        }
    }
}

extension Engine {
    /// Native replies and close barriers share the ordinary input sequence.
    @discardableResult
    func submit(_ event: DocumentEvent) -> Bool {
        cond.lock()
        defer { cond.unlock() }
        guard let document, phase == .running else { return false }
        switch event {
        case .close(let attempt): staged = (attempt, nextSeq)
        case .revoke(let attempt):
            if staged?.attempt == attempt { staged = nil }
        case .reply(let key, _): guard key.session == document.id else { return false }
        default: return false
        }
        queue.append(Pending(event: event, entry: false, seq: nextSeq, time: hostNow()))
        nextSeq += 1
        cond.broadcast()
        return true
    }

    /// Called under cond. Refusal is visible, advances the text shadow on
    /// publication, and invalidates any close already admitted.
    private func refuseDocumentInput() {
        staged = nil
        if let onRefusal { DispatchQueue.main.async { onRefusal() } }
    }

    private func driveDocument(_ session: DocumentSession, _ first: DocumentFrame) throws {
        var frame = first
        var covered: UInt64 = 0
        var inputTime: Double?
        var elapsed = 0.0
        var remaining: ArraySlice<Pending> = []
        while true {
            guard frame.frame.surfaces.filter({ $0.kind == .window }).count == 1 else {
                throw SessionFailure.frame
            }
            try publish(frame.frame, document: frame, throughSeq: covered, inputTime: inputTime, stepMs: elapsed)
            cond.lock()
            if remaining.isEmpty { waitForInput() }
            guard phase == .running else { cond.unlock(); return }
            if remaining.isEmpty {
                let end = inputBoundary ?? queue.endIndex
                remaining = queue[..<end]
                queue.removeFirst(end)
            }
            advancingClock = remaining.isEmpty
            cond.unlock()

            // A count split can still exceed the byte budget. An envelope
            // refusal happens before C steps. Retry only that preflight,
            // restoring the motion classifier before taking a shorter prefix.
            let start = hostNow()
            let window = frame.frame.surfaces.first { $0.kind == .window }?.place
            let down = primaryDown
            var n = min(remaining.count, DocumentLimits.count - 1)
            while true {
                let batch = remaining.prefix(n)
                let bytes: [UInt8]
                do {
                    bytes = try encodeDocumentEvents(session: session.id,
                        events: ordered(batch, held: false, window: window), limits: session.limits)
                } catch DocumentCodecError.envelope {
                    primaryDown = down
                    if n > 1 { n /= 2; continue }
                    guard case .input(let event) = batch.first?.event else { throw DocumentCodecError.envelope }
                    var replacement: [DocumentEvent] = [.input(.clock(HostClock.now()))]
                    if case let .reply(id, _) = event {
                        // World has completed the request. Answer the same id
                        // once, without replaying an effect or losing a waiter.
                        let failure = Reply.failed(.invalid, "Reply exceeds document input limit")
                        replacement.append(.input(.reply(id: id, failure)))
                    } else {
                        cond.lock()
                        refuseDocumentInput()
                        cond.unlock()
                    }
                    bytes = try encodeDocumentEvents(session: session.id,
                        events: replacement, limits: session.limits)
                }
                // Once stepped, even a small malformed output is terminal.
                frame = try session.advance(bytes)
                inputTime = batch.first?.time
                covered = batch.last?.seq ?? covered
                remaining = remaining.count == n ? [] : remaining.dropFirst(n)
                elapsed = (hostNow() - start) * 1000
                break
            }
        }
    }

    struct Approval {
        let engine: Engine
        let session: UInt64
        let version: Int
    }

    /// Main holds membership fixed throughout this synchronous call. No
    /// callbacks, World operations or condition waits inside the lock set.
    static func commit(_ approvals: [Approval], for attempt: DocumentAttempt) -> Bool {
        let ordered = approvals.sorted { ObjectIdentifier($0.engine) < ObjectIdentifier($1.engine) }
        guard !ordered.isEmpty, Set(ordered.map({ ObjectIdentifier($0.engine) })).count == ordered.count,
              Set(ordered.map(\.session)).count == ordered.count else { return false }
        for a in ordered { a.engine.cond.lock() }
        defer { for a in ordered.reversed() { a.engine.cond.unlock() } }
        let now = HostClock.monoMs()
        for a in ordered {
            let e = a.engine
            guard e.phase == .running, e.document?.id == a.session,
                  let staged = e.staged, staged.attempt == attempt, staged.barrier <= e.through,
                  e.vote?.attempt == attempt, e.vote?.decision == .accept,
                  let latest = e.latestPublished, latest.version == a.version,
                  e.queue.isEmpty, e.through == e.nextSeq - 1, e.restarts.isEmpty,
                  !e.advancingClock, !e.wakeDue, (latest.frame.wake ?? .max) > now else { return false }
        }
        for a in ordered {
            a.engine.closeCommitted = true
            a.engine.endSession()
        }
        return true
    }
}

extension Engine {
    // A native writer steps alone. Its zero or more clipboard effects
    // belong to its captured board, even if the view has since switched.
    // A pending restart runs before the first post-restart reservation.
    // A dependent replacement also steps alone, against the frame
    // immediately preceding its sequence, even in a single queue drain.
    private var inputBoundary: Int? {
        guard lastRange > through || !copies.isEmpty || !blocked.isEmpty else { return nil }
        for (i, input) in queue.enumerated() {
            if input.basis != nil {
                return i == 0 && input.seq < (restarts.first?.seq ?? .max) ? 1 : i
            }
            if blocked.contains(input.seq) { return i }
            if copies[input.seq] != nil { return i == 0 && restarts.isEmpty ? 1 : i }
        }
        return nil
    }

    /// A reserved event owns its sequence immediately. No drain (including
    /// a close barrier) can pass its unfilled slot.
    func reserve(_ event: Event, copy: ClipboardCopy?, blocked wait: Bool) -> UInt64? {
        cond.lock()
        defer { cond.unlock() }
        guard accepting else { return nil }
        let seq = enqueueLocked([event], time: hostNow(), fromWorld: false, entry: false)
        if wait { blocked.insert(seq) }
        copies[seq] = copy
        return seq
    }

    func resolve(_ seq: UInt64, _ event: Event) {
        cond.lock()
        defer { cond.unlock() }
        guard blocked.remove(seq) != nil, let i = queue.firstIndex(where: { $0.seq == seq }) else { return }
        queue[i].event = .input(event)
        cond.broadcast()
    }

    /// A disappearing producer cannot deliver a reserved native copy.
    func abandonClipboard() {
        cond.lock()
        defer { cond.unlock() }
        guard !copies.isEmpty else { return }
        if accepting { endSession() }
        cancelCopies()
    }

    private func cancelCopies() {
        queue.removeAll { blocked.contains($0.seq) }
        blocked.removeAll()
        for copy in copies.values { DispatchQueue.main.async { copy.finish() } }
        copies.removeAll()
        effects.removeAll { if case .setClipboard = $0.0 { true } else { false } }
    }
}
