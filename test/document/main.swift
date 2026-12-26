// Headless linked replay. No NSApplication, launch flags or live fallback.
// check.sh puts this executable in its own empty, disposable directory.
import Foundation
import CairnHost
import CairnFrame
import CLean

func check(_ ok: Bool, _ reason: String, line: Int = #line) {
    if !ok {
        FileHandle.standardError.write(Data("document-check:\(line): \(reason)\n".utf8))
        exit(2)
    }
}

func rejects<T>(_ label: String, _ action: () throws -> T) {
    do { _ = try action(); check(false, "accepted \(label)") } catch {}
}

let app = LeanApp(module: runtime_initialize_cairn_Cairn_DocumentTest,
                  initialize: { cairn_app_init($0, $1, $2) },
                  step: { cairn_app_step($0, $1) }, frame: { cairn_app_frame($0) },
                  codec: FrameV1Codec())
let limits = DocumentLimits(file: 524288, recovery: 528384)
let size = Size(w: 320, h: 160)
let clock = Time(mono: 100, wall: 0, zone: 0)
let win = DocumentAttempt(id: 1, scope: .window)
let quit = DocumentAttempt(id: 2, scope: .application)
let enter = DocumentEvent.input(.key(.enter, Mods()))
let save = DocumentEvent.input(.surface(place: 9301, .key(.char("s"), Mods(command: true))))

func press(_ c: UInt32, _ k: UInt32 = 0) -> DocumentEvent {
    .input(.menuSelect(place: 9301, ControlRef(claim: c, key: k)))
}

func only(_ f: DocumentFrame, _ cmd: DocumentCommand, line: Int = #line) -> DocumentRequest {
    check(f.requests.map(\.command) == [cmd], "expected \(cmd), got \(f.requests)", line: line)
    return f.requests[0]
}

func start(_ s: DocumentSession, _ seed: DocumentBootstrap) throws -> DocumentFrame {
    try s.start(size: size, scalePercent: 100, bootstrap: seed, clock: clock)
}

func bytes(_ obj: OpaquePointer?) -> [UInt8] { LeanRuntime.withBytes(obj!) { Array($0) } }

func decode(_ b: [UInt8], _ id: UInt64 = 55) throws -> DocumentFrame {
    try b.withUnsafeBytes { try DocumentFrame(decoding: $0, session: id, limits: limits) }
}

func corpus() throws {
    let failures: [DocumentFailure] = [.owned(.max), .busy, .stale, .unaccepted, .changed,
                                        .unsafe, .tooLarge, .io(-52), .io(.max), .uncertain, .unsupported, .stopped]
    var total = 0
    for i: UInt32 in [0, 1, 2, 3, 7, 31, 255, 256, 4095] {
        let raw = bytes(cairn_document_test_frame(i))
        let f = try decode(raw)
        let l = 4294967296 + UInt64(i)
        let a = DocumentAttempt(id: 42, scope: i % 2 == 0 ? .window : .application)
        let data = (0..<Int(i)).map { UInt8(truncatingIfNeeded: $0) }
        let cmds: [DocumentCommand] = [.new, .open,
            .destination(current: nil, attempt: nil, suggestion: "Résumé"),
            .destination(current: l, attempt: a, suggestion: "文"), .confirm(a, name: "Save?"),
            .reread(l), .accept(l), .recheck(l), .write(l, data), .promote(l), .release(l),
            .releaseUnsupported(l), .releaseOversize(l)]
        check(f.requests.map(\.command) == cmds && f.title == "✎" && f.binding == l &&
              f.edited == (i % 2 == 1) && f.vote?.attempt == a &&
              f.vote?.decision.rawValue == UInt16(1 + i % 3), "Lean corpus \(i)")
        let obs = DocumentObservation(lease: l, bytes: i == 1 ? nil : data)
        let outcomes: [DocumentOutcome] = [.cancelled, .choice(.save), .choice(.discard),
            .staged("文", obs), .spawned(.max), .observed(obs), .advanced(l), .released] + failures.map { .failed($0) }
        let events: [DocumentEvent] = [.bootstrap(.new("A")), .bootstrap(.open("🪶", obs)),
            .bootstrap(.recovered("draft", data)), .close(a), .revoke(a),
            .input(.pointerMove(.init(x: -1, y: 1))), .input(.pointerHover(.init(x: -1, y: 1))), enter, save] +
            f.requests.flatMap { r in outcomes.map(r.reply) }
        let b = try encodeDocumentEvents(session: 55, events: events, limits: limits)
        check(bytes(cairn_document_test_echo(LeanRuntime.bytes(b))) == b, "Swift to Lean parity \(i)")
        total += events.count
        if i == 0 {
            for end in 0..<raw.count { rejects("truncated CADF \(end)") { try decode(Array(raw.prefix(end))) } }
            rejects("trailing byte") { try decode(raw + [0]) }
            rejects("legacy reader") { try Frame(bytes: raw) }
            rejects("wrong incarnation") { try decode(raw, 54) }
            for (index, value): (Int, UInt8) in [(4,2), (7,1), (20,255), (23,2), (24,2),
                (33,2), (42,2), (43,4), (47,255), (56,250)] {
                var broken = raw
                broken[index] = value
                rejects("bad CADF at \(index)") { try decode(broken) }
            }
            var invalid = b
            invalid[invalid.count - 1] = 255
            check(bytes(cairn_document_test_echo(LeanRuntime.bytes(invalid))).isEmpty, "unknown CADE failure")
            var nested = raw
            let j = nested.indices.first { nested[$0...].starts(with: [67,65,70,82]) }!
            nested[j+4] = 14
            nested[j+6] = 1
            rejects("guarded inner frame") { try decode(nested) }
        }
    }
    print("document-check: \(total) mixed Swift records, 9 Lean frames, all commands and failures, truncations and wrong modes")
}

func nativeBoundary() throws {
    var table = cairn_exports(module: app.module, context: nil,
        init: { _,w,h,z in cairn_app_init(w,h,z) },
        step: { _,s,e in cairn_app_step(s,e) },
        frame: { _,s in cairn_app_frame(s) })
    func open(_ id: UInt64?) -> OpaquePointer {
        var s: OpaquePointer?
        let v = UInt32(CAIRN_SESSION_ABI)
        let status = id.map { cairn_document_session_open(v, &table, 1, 320, 160, 100, $0, &s) }
            ?? cairn_session_open(v, &table, 1, 320, 160, 100, &s)
        check(status == CAIRN_OK, "C open")
        return s!
    }
    func send(_ s: OpaquePointer, _ b: [UInt8]) -> cairn_status {
        b.withUnsafeBufferPointer { cairn_session_step(s, $0.baseAddress, $0.count) }
    }
    func read(_ s: OpaquePointer, bad: Bool = false) -> [UInt8] {
        var data: [UInt8] = []
        let result = withUnsafeMutablePointer(to: &data) { ptr in
            cairn_session_frame(s, { ctx, p, n in
                let value = Array(UnsafeBufferPointer(start: p, count: n))
                ctx!.assumingMemoryBound(to: [UInt8].self).pointee = value
                return true
            }, ptr)
        }
        check(result == (bad ? CAIRN_BAD_FRAME : CAIRN_OK), "C read \(result)")
        return data
    }
    let boot: [DocumentEvent] = [.bootstrap(.new("Untitled")), .input(.clock(clock))]
    func encode(_ es: [DocumentEvent]) throws -> [UInt8] {
        try encodeDocumentEvents(session: 55, events: es, limits: limits)
    }
    let first = try encode(boot)
    let legacy = open(nil)
    check(send(legacy, first) == CAIRN_BAD_EVENTS, "old C accepts new input")
    check(read(legacy, bad: true).isEmpty, "unseeded frame")
    check(cairn_session_close(legacy) == CAIRN_OK, "legacy close")
    let s = open(55)
    defer { check(cairn_session_close(s) == CAIRN_OK, "C close") }
    check(send(s, encodeEvents([])) == CAIRN_BAD_EVENTS, "wrong mode")
    for index in [0,4,7,8,19] {
        var b = first
        b[index] ^= 1
        check(send(s,b) == CAIRN_BAD_EVENTS, "C header \(index)")
    }
    check(send(s,first) == CAIRN_OK, "C bootstrap")
    let initial = read(s)
    check(initial == read(s), "read changed bootstrap")
    let ordinary: [Event] = [.clock(.init(mono: 300, wall: 0, zone: 0)),
                             .pointerHover(.init(x: 2, y: 3)), .insertText("é"), .key(.enter, Mods())]
    let original = bytes(cairn_document_test_legacy(LeanRuntime.bytes(encodeEvents(ordinary))))
    check(send(s, try encode(ordinary.map(DocumentEvent.input))) == CAIRN_OK, "ordinary batch")
    check(read(s).suffix(original.count).elementsEqual(original), "legacy byte parity")
    check(send(s, try encode([save])) == CAIRN_OK, "save")
    let saved = read(s)
    check(try saved == read(s) && (try decode(saved)).requests.count == 1, "repeat publication")
    check(try send(s, try encode([])) == CAIRN_OK && (try decode(read(s))).requests.isEmpty, "duplicated save")
    let motion = try encode([.input(.pointerHover(.init(x: 1, y: 2)))])
    let close = try encode([.close(win)])
    var malformed = [Array(close.dropLast()), close + [0], first]
    for offset in [22,23,24] {
        var wrong = motion
        wrong[offset] = 2
        malformed.append(wrong)
    }
    for (i,b) in malformed.enumerated() {
        let bad = open(55)
        check(send(bad,first) == CAIRN_OK && send(bad,close) == CAIRN_OK, "prime close")
        check(try decode(read(bad)).vote?.decision == .accept, "prime vote")
        check(send(bad,b) == CAIRN_OK, "body passed C")
        let status = cairn_session_frame(bad, { _,_,_ in true }, nil)
        check(status == CAIRN_BAD_FRAME, "malformed batch \(i) left an accepted vote readable")
        check(send(bad,first) == CAIRN_BAD_FRAME, "fault not latched")
        check(cairn_session_close(bad) == CAIRN_OK, "fault close")
    }
    let unseeded = open(55)
    check(send(unseeded, try encode([])) == CAIRN_OK && read(unseeded,bad: true).isEmpty, "missing bootstrap")
    check(cairn_session_close(unseeded) == CAIRN_OK, "unseeded close")
    // Even a permissive reader cannot negotiate a profile change.
    table.frame = { _, state in
        cairn_lean_dec(state)
        return cairn_document_test_frame(0)
    }
    for id: UInt64? in [nil, 54] {
        let mismatch = open(id)
        check(read(mismatch, bad: true).isEmpty, "wrong frame incarnation or mode")
        check(cairn_session_close(mismatch) == CAIRN_OK, "mismatch close")
    }
    table.frame = { _, state in
        cairn_lean_dec(state)
        return cairn_document_test_legacy(LeanRuntime.bytes(encodeEvents([])))
    }
    let downgraded = open(55)
    check(read(downgraded, bad: true).isEmpty, "legacy frame in document mode")
    check(cairn_session_close(downgraded) == CAIRN_OK, "downgrade close")
    print("document-check: C pin, startup, malformed data, repeat reads and byte-identical legacy frame (\(original.count) bytes)")
}

func replayFiles() throws {
    let files = LocalDocumentFiles.shared
    let owner = files.begin(maxBytes: limits.file)
    defer { files.end(owner) }
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let source = root.appendingPathComponent("original"), target = root.appendingPathComponent("copy")
    try Data("ab".utf8).write(to: source, options: .withoutOverwriting)
    let obs = try files.observe(source, for: owner)
    let s = DocumentSession(app: app, id: 21, limits: limits)
    defer { s.close() }
    let first = try start(s, .open("Original", .init(lease: 1, bytes: obs.bytes)))
    let accept = only(first, .accept(1))
    check(first.binding == nil && first.frame.textInput?.text == "ab", "early binding")
    let accepted = try files.accept(obs.lease, for: owner)
    let opened = try s.step([accept.reply(.advanced(2))])
    check(opened.binding == 2 && !opened.edited, "open acknowledgement")
    // A stale confirmed menu item is never rebound. Return enables the queued key
    // in this batch. The next edit must survive the successful acknowledgement.
    let edit = try s.step([.input(.insertText("c")), enter, press(9303), save,
                           .input(.insertText("d")), .close(win)])
    let write = only(edit, .write(2, Array("abc".utf8)))
    check(edit.frame.textInput?.text == "abcd" && edit.vote?.decision == .wait, "no-gap edit")
    let wrong = [DocumentTarget.file(.write, 1), .file(.accept, 2), .file(.promote, 2)]
    for t in wrong {
        let key = DocumentKey(session: s.id, id: write.key.id, target: t)
        let f = try s.step([.reply(key, .advanced(3)), write.reply(.released), write.reply(.advanced(2))])
        check(f.binding == 2 && f.edited && f.vote?.decision == .wait && f.requests.isEmpty, "wrong operation")
    }
    guard case let .write(_, bytes) = write.command else { exit(1) }
    let written = try files.write(bytes, to: accepted, for: owner)
    let dirty = try s.step([.revoke(win), write.reply(.advanced(3))])
    check(dirty.vote == nil && dirty.binding == 3 && dirty.edited, "revoked write lost or acknowledged later edit")
    let choose = only(try s.step([press(9304)]), .destination(current: 3, attempt: nil, suggestion: "Original"))
    let candidate = try files.stage(target, for: owner, replacing: written)
    let staged = try s.step([choose.reply(.staged("Copy", .init(lease: 4, bytes: candidate.bytes)))])
    let use = only(staged, .accept(4))
    let ready = try files.accept(candidate.lease, for: owner)
    let saveAs = only(try s.step([use.reply(.advanced(5))]), .write(5, Array("abcd".utf8)))
    guard case let .write(_, data) = saveAs.command else { exit(1) }
    let receipt = try files.write(data, to: ready, for: owner)
    let waiting = try s.step([saveAs.reply(.advanced(6)), .close(quit)])
    check(waiting.title == "Original" && waiting.binding == 3 && waiting.edited &&
          waiting.vote?.decision == .wait, "binding before promotion")
    let promote = only(waiting, .promote(6))
    _ = try files.promote(receipt, for: owner)
    let done = try s.step([promote.reply(.advanced(7)), write.reply(.advanced(99)),
                           choose.reply(.staged("Late", .init(lease: 100, bytes: nil)))])
    check(done.title == "Copy" && done.binding == 7 && !done.edited && done.requests.isEmpty &&
          done.vote?.decision == .accept && done.vote?.attempt == quit, "promotion or duplicate")
    let old = try Data(contentsOf: source), new = try Data(contentsOf: target)
    check(old == Data("abc".utf8) && new == Data("abcd".utf8), "exact file contents")
    let failed = only(try s.step([.revoke(quit), .input(.insertText("e")), enter, save]),
                      .write(7, Array("abcde".utf8)))
    let retained = try s.step([failed.reply(.failed(.changed)), failed.reply(.advanced(8))])
    check(retained.binding == 7 && retained.edited && retained.frame.textInput?.text == "abcde", "failed write")
    let retry = only(try s.step([save]), .write(7, Array("abcde".utf8)))
    let uncertain = try s.step([retry.reply(.failed(.uncertain)), save, press(9304)])
    check(uncertain.edited && uncertain.binding == 7 && uncertain.requests.isEmpty, "uncertain retry")
    print("document-check: private LocalDocumentFiles open, Return then ⌘S, later edit, revoke, Save As, promotion, stale and failed writes")
}

func replayAttempts(_ s: DocumentSession) throws {
    let r = DocumentSession(app: app, id: 12, limits: limits)
    defer { r.close() }
    let recovered = try start(r, .recovered("Original", Array("restored".utf8)))
    check(recovered.binding == nil && recovered.edited && recovered.title == "Untitled" &&
          recovered.requests.isEmpty, "recovery authority")
    let both = try s.step([press(9305), press(9305, 1)])
    check(both.requests.map(\.command) == [.new, .open] && both.requests.map(\.key.id) == [1,2], "lost issues")
    let opened = both.requests[1]
    rejects("key window routing") { try r.step([opened.reply(.cancelled)]) }
    let again = try s.step([press(9305,1), opened.reply(.cancelled), both.requests[0].reply(.spawned(30))])
    let other = only(again, .open)
    check(other.key.id == 3, "request reuse")
    let clean = try s.step([opened.reply(.cancelled), other.reply(.spawned(31)), .close(win)])
    check(clean.vote?.attempt == win && clean.vote?.decision == .accept, "clean close")
    let late = try s.step([press(9306), press(9308)])
    check(late.vote?.decision == .decline && late.edited && late.frame.textInput?.text == "!" &&
          late.requestsQuit && !late.frame.effects.contains(.quit), "second appearance or quit")
    let w = only(try r.step([.close(win)]), .confirm(win, name: "Untitled"))
    let q = only(try r.step([.close(quit)]), .confirm(quit, name: "Untitled"))
    let fake = DocumentAttempt(id: quit.id, scope: .window)
    let forged = DocumentKey(session: 12, id: q.key.id, target: .confirm(fake))
    let stale = try r.step([.revoke(fake), .close(win), .close(fake), w.reply(.cancelled),
                            .reply(forged, .choice(.discard)), w.reply(.choice(.discard))])
    check(stale.vote?.attempt == quit && stale.vote?.decision == .wait, "stale cancel or wrong scope")
    let picker = only(try r.step([q.reply(.choice(.save))]),
                      .destination(current: nil, attempt: quit, suggestion: "Untitled"))
    let withdrawn = try r.step([.revoke(quit), .close(quit), picker.reply(.staged("late", .init(lease: 4, bytes: nil)))])
    let release = only(withdrawn, .release(4))
    check(withdrawn.binding == nil && withdrawn.vote == nil, "revocation")
    let a = DocumentAttempt(id: 3, scope: .window)
    let pending = only(try r.step([release.reply(.released), .close(a)]), .confirm(a, name: "Untitled"))
    let cancel = try r.step([pending.reply(.cancelled), pending.reply(.choice(.discard))])
    check(cancel.vote?.decision == .decline && cancel.edited, "cancel")
    let b = DocumentAttempt(id: 4, scope: .application)
    let confirm = only(try r.step([.close(b)]), .confirm(b, name: "Untitled"))
    let discard = try r.step([confirm.reply(.choice(.discard))])
    check(discard.vote?.decision == .accept && discard.edited, "discard changed revision")
    let changed = try r.step([.input(.insertText("!"))])
    check(changed.vote?.decision == .decline && changed.edited, "consent survived edit")
    let ask = only(try r.step([.revoke(b), press(9304)]),
                   .destination(current: nil, attempt: nil, suggestion: "Untitled"))
    let cancelled = try r.step([ask.reply(.cancelled), ask.reply(.staged("bad", .init(lease: 9, bytes: nil)))])
    check(cancelled.requests.isEmpty && cancelled.binding == nil && cancelled.edited, "duplicate after picker cancel")
    print("document-check: independent origins, new/open, clean and late appearance, scope, revoke, cancel, discard, abandoned stage")
}

func replayHover() throws {
    let s = DocumentSession(app: app, id: 13, limits: limits)
    defer { s.close() }
    _ = try start(s, .new("Marker"))
    let p = Point(x: 10, y: 55), q = Point(x: 50, y: 55)
    let down = DocumentEvent.input(.pointerDown(p, .primary, clicks: 1, Mods()))
    let move = DocumentEvent.input(.pointerMove(q))
    let hover = Event.pointerHover(q)
    let f = try s.step([down, .input(.surface(place: 999, hover)), move, .input(hover), move])
    check(f.frame.ax.contains { $0.label == "Samples 1" }, "foreign hover or lost release")
    let g = try s.step([down, .input(.surface(place: 9300, hover)), move])
    check(g.frame.ax.contains { $0.label == "Samples 1" }, "local wrapped hover")
    print("document-check: held sample, missed release, local and foreign wrapped hover")
}

func replayLimits() throws {
    let small = DocumentLimits(file: 2, recovery: 4)
    let s = DocumentSession(app: app, id: 14, limits: small)
    defer { s.close() }
    rejects("oversized recovery") { try start(s, .recovered("x", [1,2,3,4,5])) }
    rejects("oversized observation") { try start(s, .open("x", .init(lease: 1, bytes: [1,2,3]))) }
    let empty = try start(s, .open("x", .init(lease: 1, bytes: [])))
    let a = only(empty, .accept(1))
    let large = try s.step([a.reply(.advanced(2)), .input(.insertText("abc")), enter, save])
    check(large.requests.isEmpty && large.refusals.count == 1 && large.edited, "oversized write escaped")
    let refused = try s.step(large.refusals)
    check(refused.edited && refused.frame.textInput?.text == "abc" && refused.binding == 2, "lost edits")
    for (i,data) in [nil, [UInt8(255)]].enumerated() {
        let bad = DocumentSession(app: app, id: UInt64(16+i), limits: small)
        defer { bad.close() }
        let f = try start(bad, .open("x", .init(lease: 1, bytes: data)))
        _ = only(f, .release(1))
        check(f.binding == nil, "missing/invalid accepted")
    }
    let draft = DocumentSession(app: app, id: 18, limits: small)
    defer { draft.close() }
    check(try start(draft, .recovered("x", [65,66,67])).edited, "recovery bound")
    print("document-check: independent file and recovery bounds, missing versus empty, invalid UTF-8 and no oversize dispatch")
}

func publication() throws {
    let s = DocumentSession(app: app, id: 28, limits: limits)
    defer { s.close() }
    let a = only(try start(s, .open("Note", .init(lease: 1, bytes: []))), .accept(1))
    let w = only(try s.step([a.reply(.advanced(2)), .input(.insertText("v")), .close(win)]),
                 .confirm(win, name: "Note"))
    let revoked = try s.step([w.reply(.choice(.save)), .revoke(win)])
    check(revoked.requests.isEmpty && revoked.vote == nil && revoked.edited, "unissued write escaped")
    let q = only(try s.step([.close(quit)]), .confirm(quit, name: "Note"))
    let issued = only(try s.step([q.reply(.choice(.save))]), .write(2, [118]))
    let done = try s.step([.revoke(quit), issued.reply(.advanced(3))])
    check(done.vote == nil && !done.edited && done.binding == 3, "published write lost")
    print("document-check: revoked unissued close write, acknowledged already published write")
}

func editorBudget() throws {
    let s = DocumentSession(app: app, id: 25, limits: limits)
    defer { s.close() }
    let accept = only(try start(s, .open("Line", .init(lease: 1, bytes: [65]))), .accept(1))
    _ = try s.step([accept.reply(.advanced(2)), .input(.paste("B")), .close(win)])
    let ask = only(try s.step([.close(quit)]), .confirm(quit, name: "Line"))
    check(try s.step([ask.reply(.choice(.discard))]).vote?.decision == .accept, "prime discard")
    let million = String(repeating: "x", count: 1_000_000)
    func refused(_ event: DocumentEvent, _ expected: String, line: Int = #line) throws {
        let f = try s.step([event])
        check(f.frame.textInput?.text == expected && f.frame.ax.contains { $0.label == "Edit too large" } &&
              f.vote?.decision != .accept && f.requests.isEmpty && f.edited, "oversize edit committed", line: line)
    }
    for _ in 0..<6 { try refused(.input(.insertText(million)), "AB") }
    try refused(.input(.paste(million)), "AB")
    try refused(.input(.setMarked(million, selStart: 0, selLen: 0)), "AB")
    let undo = try s.step([.revoke(quit), .input(.undo)])
    check(undo.frame.textInput?.text == "A", "refusal changed undo history")
    let redo = try s.step([.input(.redo)])
    check(redo.frame.textInput?.text == "AB", "refusal changed redo history")

    let cap = Int(limits.file)
    let almost = String(repeating: "a", count: cap - 2)
    let exact = almost + "é"
    let pasted = try s.step([.input(.selectAll), .input(.paste(almost))])
    check(pasted.frame.textInput?.text == almost, "within-bound paste")
    try refused(.input(.insertText("文")), almost)
    let full = try s.step([.input(.insertText("é"))])
    check(full.frame.textInput?.text == exact, "exact byte limit refused")
    try refused(.input(.paste("!")), exact)
    let w = only(try s.step([enter,save]), .write(2, Array(exact.utf8)))
    let saved = try s.step([w.reply(.advanced(3))])
    check(!saved.edited && saved.binding == 3, "exact cap save")
    let small = only(try s.step([.input(.selectAll), .input(.insertText("ok")), enter, save]),
                     .write(3, Array("ok".utf8)))
    check(try !s.step([small.reply(.advanced(4))]).edited, "small save after refusal")
    let bound = DocumentSession(app: app, id: 26, limits: limits)
    defer { bound.close() }
    let opening = try start(bound, .open("Full", .init(lease: 1, bytes: [UInt8](repeating: 97, count: cap))))
    _ = only(opening, .accept(1))
    check(opening.frame.textInput?.text.utf8.count == cap, "exact file cap")
    print("document-check: six 1M edits, paste, IME, discard invalidation, undo/redo, 524288 UTF-8 bytes, smaller save")
}

func replacementBudget() throws {
    for marking in [false, true] {
        let s = DocumentSession(app: app, id: marking ? 35 : 36, limits: limits)
        defer { s.close() }
        _ = try start(s, .recovered("draft", Array("1234".utf8)))
        let marked = try s.step([.input(.setMarked("composition", selStart: 2, selLen: 4,
            replacing: .init(start: 1, end: 2))), .close(win)])
        let ask = only(marked, .confirm(win, name: "Untitled"))
        let before = try s.step([ask.reply(.choice(.discard))])
        check(before.frame.textInput?.marked != nil && before.vote?.decision == .accept, "prior composition")
        func change(_ count: Int) -> DocumentEvent {
            let text = String(repeating: "a", count: count)
            let range = ScalarRange(start: 1, end: 4)
            return .input(marking ? .setMarked(text, selStart: 0, selLen: 1, replacing: range)
                                 : .insertText(text, replacing: range))
        }
        let exact = Int(limits.file) - before.frame.textInput!.text.utf8.count + 3
        let refused = try s.step([change(exact + 1)])
        check(refused.frame.textInput == before.frame.textInput && refused.vote?.decision == .decline,
              "refused replacement moved the caret, lost composition or preserved consent")
        let full = try s.step([.revoke(win), change(exact)])
        check(full.frame.textInput?.text.utf8.count == Int(limits.file), "exact replacement refused")
        check(try s.step([.input(.undo)]).frame.textInput?.text == before.frame.textInput?.text,
              "undo skipped prior draft")
        check(try s.step([.input(.undo)]).frame.textInput?.text == "1234", "refusal changed history")
        check(try s.step([.input(.redo)]).frame.textInput?.text == before.frame.textInput?.text,
              "redo lost prior draft")
    }
    print("document-check: explicit insert and mark preserve selection and history on refusal, exact limit accepted")
}

func initialFailure() throws {
    let s = DocumentSession(app: app, id: 27, limits: limits)
    defer { s.close() }
    let files = LocalDocumentFiles.shared
    let owner = files.begin(maxBytes: 8)
    defer { files.end(owner) }
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let source = root.appendingPathComponent("refused"), target = root.appendingPathComponent("recovered")
    try Data("ab".utf8).write(to: source, options: .withoutOverwriting)
    let obs = try files.observe(source, for: owner)
    let first = try start(s, .open("Refused", .init(lease: 1, bytes: obs.bytes)))
    let accept = only(first, .accept(1))
    // An oversized reread freezes the observation without retiring it.
    // The real service now refuses acceptance of the same lease.
    try Data("zzzzzzzzz".utf8).write(to: source)
    do {
        _ = try files.reread(obs.lease, for: owner)
        check(false, "read oversized file")
    } catch LocalDocumentFiles.Failure.tooLarge {}
    do {
        _ = try files.accept(obs.lease, for: owner)
        check(false, "accepted blocked observation")
    } catch LocalDocumentFiles.Failure.unaccepted {}
    let failed = try s.step([accept.reply(.failed(.unaccepted)), .input(.insertText("c")), press(9304)])
    let drop = only(failed, .release(1))
    check(failed.binding == nil && failed.edited && failed.frame.textInput?.text == "abc", "failed initial accept")
    try files.release(obs.lease, for: owner)
    let picker = only(try s.step([drop.reply(.released), press(9304)]),
                      .destination(current: nil, attempt: nil, suggestion: "Untitled"))
    let fresh = try files.stage(target, for: owner, replacing: nil)
    let a = only(try s.step([picker.reply(.staged("Recovered", .init(lease: 2, bytes: fresh.bytes)))]), .accept(2))
    let ready = try files.accept(fresh.lease, for: owner)
    let w = only(try s.step([a.reply(.advanced(3))]), .write(3, Array("abc".utf8)))
    guard case let .write(_, bytes) = w.command else { exit(1) }
    let written = try files.write(bytes, to: ready, for: owner)
    let promote = only(try s.step([w.reply(.advanced(4))]), .promote(4))
    _ = try files.promote(written, for: owner)
    let done = try s.step([promote.reply(.advanced(5))])
    let old = try Data(contentsOf: source), new = try Data(contentsOf: target)
    check(old == Data("zzzzzzzzz".utf8) && new == Data("abc".utf8) && done.binding == 5 && !done.edited,
          "recovered binding")
    print("document-check: initial accept failed, exact reservation released, original preserved and Save As succeeded")
}

func run() throws {
    let s = DocumentSession(app: app, id: 11, limits: limits)
    defer { s.close() }
    let first = try start(s, .new("Scratch"))
    check(first.title == "Scratch" && !first.edited && first.vote == nil &&
          first.frame.effects == [.setTimer(name: "seed", ms: 20), .setTimer(name: "init", ms: 100)] &&
          first.frame.subs == [.start(id: 1, .every(ms: 500))] && first.frame.wake == 120, "seed delivery")
    rejects("second start") { try start(s, .new("B")) }
    rejects("second seed") { try s.step([.bootstrap(.new("B"))]) }
    try nativeBoundary()
    try corpus()
    try replayAttempts(s)
    try replayFiles()
    try replayHover()
    try replayLimits()
    try initialFailure()
    try publication()
    try replacementBudget()
    try editorBudget()
}

let worker = Thread {
    do { try run() }
    catch { print("document-check: \(error)"); exit(1) }
}
worker.stackSize = 64 * 1024 * 1024
worker.start()
while !worker.isFinished { Thread.sleep(forTimeInterval: 0.01) }
