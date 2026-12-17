import CVimeABI
import Foundation

/// Handles, frame revisions and receipts share a process-wide sequence so a
/// callback from a closed session cannot accidentally target its replacement.
@MainActor private final class ABISession {
    static var live: [UInt64: ABISession] = [:]
    private static var next: UInt64 = 0
    static func id() -> UInt64 {
        next += 1
        return next
    }

    let input: any KeyboardInputSession
    var busy = false
    var revision = ABISession.id()
    var displayed: UInt64 = 0
    var tokens: [CandidateSelectionToken?] = []
    var pending: [KeyboardEdit] = []
    var delivered: [KeyboardEdit] = []
    var receipt: UInt64 = 0

    init(_ input: any KeyboardInputSession) {
        self.input = input
        input.onCandidatesChange = { [weak self] in self?.revision = ABISession.id() }
        input.onCommittedEdits = { [weak self] batch in
            guard let self, batch.hostEpoch == self.input.hostEpoch else { return }
            self.pending += batch.edits
            self.revision = ABISession.id()
        }
    }

    func send(_ command: Int, _ bytes: UnsafePointer<CChar>?, _ length: Int,
              _ value: Int64, _ frame: UInt64) -> Int {
        guard pending.isEmpty, receipt == 0 else { return VIME1_BUSY }
        let action: VimeInputCommand
        switch command {
        case VIME1_TYPE, VIME1_LITERAL, VIME1_SYLLABLE:
            guard let bytes, length > 0,
                  let text = String(bytes: UnsafeRawBufferPointer(start: bytes, count: length), encoding: .utf8)
            else { return VIME1_INVALID }
            action = command == VIME1_TYPE ? .type(text) : command == VIME1_LITERAL ? .literal(text) : .syllable(text)
        case VIME1_BACKSPACE: action = .backspace
        case VIME1_SPACE: action = .space
        case VIME1_ENTER: action = .enter
        case VIME1_CONFIRM: action = .confirmAll
        case VIME1_SELECT:
            guard frame == revision, frame == displayed, input.candidatesAreCurrent else { return VIME1_STALE }
            guard let index = Int(exactly: value), tokens.indices.contains(index),
                  let token = tokens[index] else { return VIME1_INVALID }
            action = .choose(token)
        case VIME1_CARET:
            guard let offset = Int(exactly: value), offset >= 0 else { return VIME1_INVALID }
            guard let edits = input.moveCaret(toPreeditOffset: offset) else { return VIME1_UNHANDLED }
            pending += edits
            return VIME1_OK
        case VIME1_RESET:
            input.reset()
            return VIME1_OK
        default: return VIME1_INVALID
        }
        let edits = input.perform(action)
        pending += edits
        return VIME1_OK
    }

    func read(_ out: UnsafeMutablePointer<vime_v1_frame>, _ visit: vime_v1_visit, _ context: UnsafeMutableRawPointer?) {
        func emit(_ kind: Int, _ text: String = "", _ a: Int = 0, _ b: Int = 0) {
            text.withCString { visit(context, Int32(kind), $0, text.utf8.count, Int64(a), Int64(b)) }
        }
        if receipt == 0, !pending.isEmpty {
            delivered = pending
            pending = []
            receipt = Self.id()
        }
        let mark = input.markedText
        let strip = input.stripPresentations.prefix(60)
        tokens = strip.map { $0.selectionToken }
        displayed = revision
        out.pointee = vime_v1_frame(revision: displayed, receipt: receipt,
                                     composing: input.isComposing ? 1 : 0,
                                     candidates_current: input.candidatesAreCurrent ? 1 : 0)
        for edit in delivered {
            switch edit {
            case .insert(let text): emit(VIME1_INSERT, text)
            case .deleteBackward: emit(VIME1_DELETE)
            case .returnKey: emit(VIME1_RETURN)
            case .insertPair(let open, let close):
                emit(VIME1_PAIR_OPEN, open)
                emit(VIME1_PAIR_CLOSE, close)
            case .moveCursor(let x, let y): emit(VIME1_MOVE, "", x, y)
            case .deleteToLineStart: emit(VIME1_CLEAR_LINE)
            case .undoLineDeletion: emit(VIME1_UNDO_LINE)
            }
        }
        emit(VIME1_PREEDIT, mark?.text ?? "", mark?.selectedRange.location ?? 0, mark?.selectedRange.length ?? 0)
        for (index, row) in strip.enumerated() {
            emit(VIME1_CANDIDATE, row.text, index, row.consumedInputCount)
        }
    }
}

private func accessSession(_ handle: UInt64, _ body: @MainActor (ABISession) -> Int) -> Int32 {
    guard Thread.isMainThread else { return Int32(VIME1_WRONG_THREAD) }
    return MainActor.assumeIsolated {
        guard let session = ABISession.live[handle] else { return Int32(VIME1_INVALID) }
        guard !session.busy else { return Int32(VIME1_BUSY) }
        session.busy = true
        defer { session.busy = false }
        return Int32(body(session))
    }
}

@_cdecl("vime_v1_version")
public func abiVersion() -> UInt32 { 1 }

@_cdecl("vime_v1_open")
public func abiOpen(_ language: Int32) -> UInt64 {
    guard Thread.isMainThread else { return 0 }
    return MainActor.assumeIsolated {
        let input: any KeyboardInputSession
        switch Int(language) {
        case VIME1_ZH:
            guard let chinese = ChineseInputSession.bundled() else { return 0 }
            input = chinese
        case VIME1_JA, VIME1_EN:
            let keyboard = KeyboardSession(asynchronousCandidates: true, permitsLearning: false)
            if language == VIME1_EN { _ = keyboard.activateEnglish() }
            input = keyboard
        case VIME1_KO: input = KoreanInputSession()
        default: return 0
        }
        return registerABISession(input)
    }
}

/// Take ownership of a fresh session, including its update callbacks.
@MainActor func registerABISession(_ input: any KeyboardInputSession) -> UInt64 {
    let handle = ABISession.id()
    ABISession.live[handle] = ABISession(input)
    return handle
}

@_cdecl("vime_v1_close")
public func abiClose(_ handle: UInt64) -> Int32 {
    accessSession(handle) { s in
        s.input.onCommittedEdits = nil
        s.input.onCandidatesChange = nil
        s.input.reset()
        ABISession.live.removeValue(forKey: handle)
        return VIME1_OK
    }
}

@_cdecl("vime_v1_revision")
public func abiRevision(_ handle: UInt64) -> UInt64 {
    guard Thread.isMainThread else { return 0 }
    return MainActor.assumeIsolated { ABISession.live[handle]?.revision ?? 0 }
}

@_cdecl("vime_v1_send")
public func abiSend(_ handle: UInt64, _ command: Int32, _ text: UnsafePointer<CChar>?,
                    _ length: Int, _ value: Int64, _ frame: UInt64) -> Int32 {
    accessSession(handle) { s in
        let result = s.send(Int(command), text, length, value, frame)
        if result == VIME1_OK { s.revision = ABISession.id() }
        return result
    }
}

@_cdecl("vime_v1_read")
public func abiRead(_ handle: UInt64, _ out: UnsafeMutablePointer<vime_v1_frame>?,
                    _ visit: vime_v1_visit?, _ context: UnsafeMutableRawPointer?) -> Int32 {
    accessSession(handle) { s in
        guard let out, let visit else { return VIME1_INVALID }
        s.read(out, visit, context)
        return VIME1_OK
    }
}

@_cdecl("vime_v1_ack")
public func abiAck(_ handle: UInt64, _ receipt: UInt64, _ applied: Int32) -> Int32 {
    accessSession(handle) { s in
        guard receipt != 0, receipt == s.receipt else { return VIME1_STALE }
        if applied != 0 {
            s.input.didApplyEdits(s.delivered)
        } else {
            s.input.invalidateLearningFeedback()
            s.input.reset()
            s.pending = []
        }
        s.delivered = []
        s.receipt = 0
        s.revision = ABISession.id()
        return VIME1_OK
    }
}
