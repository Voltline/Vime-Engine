/// Host-independent operations. All paths keep the original session, token
/// and edit ownership. Caret moves use the optional moveCaret result.
public enum VimeInputCommand: Sendable {
    case type(String), backspace, space, enter, confirmAll, literal(String)
    case choose(CandidateSelectionToken), syllable(String)
}

public extension KeyboardInputSession {
    func perform(_ command: VimeInputCommand) -> [KeyboardEdit] {
        switch command {
        case .type(let text): type(text)
        case .backspace: backspace()
        case .space: space()
        case .enter: enter()
        case .confirmAll: confirmAll()
        case .literal(let text): insertLiteral(text)
        case .choose(let token): chooseCandidate(token)
        case .syllable(let text): chooseLeadingSyllable(text)
        }
    }
}
