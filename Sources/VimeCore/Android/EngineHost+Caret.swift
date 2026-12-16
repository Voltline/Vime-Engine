#if os(Android)
import Foundation

extension EngineHost {
    /// The user put the caret at `offset` (UTF-16) inside the marked text.
    /// Sessions that keep their caret at the end answer "unhandled", and the
    /// keyboard leaves the field's caret alone, as before.
    public func moveCaret(_ offset: Int) -> String {
        kanaToggle = nil
        guard let edits = session.moveCaret(toPreeditOffset: offset) else { return #"{"unhandled":true}"# }
        return run(edits)
    }
}
#endif
