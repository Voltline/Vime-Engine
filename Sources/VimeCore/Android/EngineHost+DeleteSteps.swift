#if os(Android)
import Foundation

/// One thing the delete key's stepwise swipe took.
enum DeleteStepItem: Equatable {
    /// Keys taken from the composition, typed again to give them back.
    case keys(String)
    /// A character of the field's text, inserted again.
    case text(String)
}

/// The delete key's stepwise swipe (KeyboardView+Keys.stepDelete on iOS):
/// each step left deletes a character, each step back gives the latest one
/// back. A swipe begun on a composition steps through its keys only and
/// leaves the field's text alone, as the line-clearing swipe does.
extension EngineHost {
    /// The swipe started: forget what an earlier one took.
    public func deleteStepsBegin() -> String {
        kanaToggle = nil
        deleteStepsTaken = []
        let pending = (session as? ChineseInputSession)?.hasPendingGlide == true
        deleteStepsKeys = session.isComposing || pending ? session.raw : nil
        session.invalidateLearningFeedback()
        return deleteStepsState([])
    }

    /// `count` below zero deletes that many characters, above zero gives back
    /// that many of them, the latest first.
    public func deleteStep(_ count: Int) -> String {
        kanaToggle = nil
        var edits: [KeyboardEdit] = []
        if count < 0 {
            for _ in 0 ..< count.magnitude {
                if let keys = deleteStepsKeys {
                    if (session as? ChineseInputSession)?.hasPendingGlide == true {
                        edits += session.backspace()
                        continue
                    }
                    guard !keys.isEmpty, session.isComposing else { break }
                    let before = session.raw
                    edits += session.backspace()
                    let after = session.raw
                    // Ordinary Chinese backspaces are queued. A middle edit
                    // or a decoded glide changes the keys synchronously.
                    let taken: String
                    if session is ChineseInputSession {
                        if after.count < keys.count {
                            let head = keys.commonPrefix(with: after).count
                            let tail = after.count - head
                            guard keys.hasSuffix(after.suffix(tail)) else { break }
                            taken = String(keys.dropFirst(head).dropLast(tail))
                            deleteStepsKeys = after
                        } else if !session.candidatesAreCurrent {
                            taken = String(keys.suffix(1))
                            deleteStepsKeys = String(keys.dropLast())
                        } else { break }
                    } else {
                        taken = after.count < before.count && before.hasPrefix(after)
                            ? String(before.dropFirst(after.count)) : ""
                        deleteStepsKeys = String(keys.dropLast(max(taken.count, 1)))
                    }
                    deleteStepsTaken.append(.keys(taken))
                } else {
                    // Only what the field shows can be given back.
                    guard let last = leftContext.last else { break }
                    deleteStepsTaken.append(.text(String(last)))
                    leftContext.removeLast()
                    session.noteDeletedBackward(count: 1)
                    edits.append(.deleteBackward)
                }
            }
        } else {
            for _ in 0 ..< count {
                guard let item = deleteStepsTaken.popLast() else { break }
                switch item {
                case .keys(let keys):
                    if !keys.isEmpty { edits += session.type(keys) }
                    if let remaining = deleteStepsKeys, session.raw.count == remaining.count + keys.count {
                        deleteStepsKeys = session.raw
                    } else {
                        deleteStepsKeys?.append(contentsOf: keys)
                    }
                case .text(let text):
                    edits += session.insertLiteral(text)
                    leftContext += text
                }
            }
        }
        if !edits.isEmpty { session.didApplyEdits(edits); recordCalibrationEdits(edits) }
        return deleteStepsState(edits)
    }

    /// The state, with `deleteTaken`: what the swipe has taken so far, as the
    /// field read it, for the prompt's caption.
    private func deleteStepsState(_ edits: [KeyboardEdit]) -> String {
        let taken = deleteStepsTaken.reversed().map { item -> String in
            switch item { case .keys(let keys): keys; case .text(let text): text }
        }.joined()
        let json = state(edits)
        guard var object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return json }
        object["deleteTaken"] = taken
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return json }
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
