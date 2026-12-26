#if os(Android)
import CVimeABI
import Foundation

private func deliver(_ state: String, to reply: vime_v1_reply, context: UnsafeMutableRawPointer?) {
    Array(state.utf16).withUnsafeBufferPointer { reply(context, $0.baseAddress, $0.count) }
}

@_cdecl("vime_v1_host_start")
public func abiHostStart(_ data: UnsafePointer<CChar>?, _ resources: UnsafePointer<CChar>?,
                         _ cache: UnsafePointer<CChar>?, _ update: vime_v1_reply?) -> Int32 {
    guard let data, let resources, let cache, let update else { return Int32(VIME1_INVALID) }
    return MainActor.assumeIsolated {
        if EngineHost.shared == nil {
            EngineHost.configure(data: URL(fileURLWithPath: String(cString: data), isDirectory: true),
                                 resources: URL(fileURLWithPath: String(cString: resources), isDirectory: true),
                                 cache: URL(fileURLWithPath: String(cString: cache), isDirectory: true))
            EngineHost.shared = EngineHost()
        }
        EngineHost.shared?.onUpdate = { deliver($0, to: update, context: nil) }
        return Int32(VIME1_OK)
    }
}

@_cdecl("vime_v1_host_send")
public func abiHostSend(_ command: Int32, _ value: Int32, _ extra: Int32, _ name: UnsafePointer<CChar>?,
                        _ text: UnsafePointer<UInt16>?, _ length: Int, _ reply: vime_v1_reply?,
                        _ context: UnsafeMutableRawPointer?) -> Int32 {
    guard length >= 0, text != nil || length == 0 else { return Int32(VIME1_INVALID) }
    let argument = String(decoding: UnsafeBufferPointer(start: text, count: length), as: UTF16.self)
    let number = Int(value)
    let state: String
    if command == VIME1_CONTROL {
        guard let name else { return Int32(VIME1_INVALID) }
        state = control(String(cString: name), number, argument)
    } else {
        guard let result: String = MainActor.assumeIsolated({
            guard let host = EngineHost.shared else { return nil }
            switch Int(command) {
            case VIME1_MODE: return host.setMode(language: number, layout: Int(extra))
            case VIME1_START_INPUT: return host.startInput()
            case VIME1_HOST_CHANGED:
                host.setLeftContext(argument)
                return host.hostChanged()
            case VIME1_LEFT_CONTEXT:
                host.setLeftContext(argument)
                return "{}"
            case VIME1_TYPE: return host.type(argument)
            case VIME1_LITERAL: return host.insertLiteral(argument)
            case VIME1_BACKSPACE: return host.backspace()
            case VIME1_SPACE: return host.space()
            case VIME1_ENTER: return host.enter()
            case VIME1_CONFIRM: return host.confirm()
            case VIME1_SELECT: return host.select(number, exposure: argument)
            case VIME1_SYLLABLE: return host.chooseSyllable(argument)
            case VIME1_CARET: return host.moveCaret(number)
            case VIME1_RESET: return host.clearComposition()
            case VIME1_KANA: return host.kana(key: number, flick: Int(extra))
            case VIME1_KANA_MODIFIER: return host.kanaModifier()
            case VIME1_KANA_PUNCTUATION: return host.kanaPunctuation(flick: number)
            default: return nil
            }
        }) else { return Int32(VIME1_INVALID) }
        state = result
    }
    if let reply { deliver(state, to: reply, context: context) }
    return Int32(VIME1_OK)
}

private func control(_ command: String, _ number: Int, _ argument: String) -> String {
    // The app's pages work on the stores without a keyboard running.
    if command == "settingsArchive" { return AndroidSettingsArchive.call(number, argument) }
    if command == "hanReading" { return AndroidHanReading.resolve(argument) }
    if command == "kanaReading" { return AndroidKanaReading.resolve(argument) }
    if command == "learned" { return AndroidLearnedWords.call(argument) }
    if command == "personalization" { return EngineHost.personalization(argument) }
    if command == "dictionary" { return MainActor.assumeIsolated { EngineHost.dictionary(argument) } }
    return MainActor.assumeIsolated {
        guard let host = EngineHost.shared else { return "{}" }
        return switch command {
        case "privateInput": { host.setPrivateInput(number != 0); return "{}" }()
        case "selectionReading": host.selectionReading(argument, begin: number == 1)
        case "restoreSelection": host.restoreSelection(argument)
        case "toggleEnglish": host.toggleEnglish()
        case "togglePrimaryVariant": host.togglePrimaryVariant()
        case "dismissSuggestions": host.dismissSuggestions()
        case "reconvertCommit": host.reconvertCommit()
        case "setLiveConversion": host.setLiveConversion(number != 0)
        case "setPreferences": host.setPreferences(argument)
        case "setExpanded": host.setExpanded(number != 0)
        case "expandedCandidates": host.expandedCandidates(limit: number)
        case "select": host.select(number, exposure: argument)
        case "selectExpanded": host.selectExpanded(number)
        case "adjustRange": host.adjustRange(number)
        case "keyInfo": host.keyInfo(argument)
        case "catalogs": host.catalogs()
        case "emojiSearch": host.emojiSearch(argument)
        case "state": host.hostChanged()
        case "spaceAlternate": host.spaceAlternate()
        case "deleteStepsBegin": host.deleteStepsBegin()
        case "deleteStep": host.deleteStep(Int(number))
        case "kanaAdvance": host.kanaAdvance()
        case "kanaUndo": host.kanaUndo()
        case "resolveLetterTap": host.resolveLetterTap(argument)
        case "candidateActions": host.candidateActions(number, expanded: argument == "expanded")
        case "forgetCandidate": host.forgetCandidate(number, expanded: argument == "expanded")
        case "chooseCharacter":
            // "index:offset", with an "expanded:" prefix for the grid.
            {
                let expanded = argument.hasPrefix("expanded:")
                return host.chooseCharacter(number, offset: Int(argument.split(separator: ":").last ?? "") ?? 0, expanded: expanded)
            }()
        case "letterTapDone": { host.letterTapDone(argument); return "{}" }()
        case "calibrationBackspace": { host.calibrationBackspace(bulk: number != 0); return "{}" }()
        case "flushCalibration": { host.flushCalibration(); host.releaseModelTransientBuffers(); return "{}" }()
        case "observeDocument": { host.observeDocument(argument); return "{}" }()
        case "releaseInactiveResources": { host.releaseInactiveResources(); return "{}" }()
        case "handleMemoryPressure": { host.handleMemoryPressure(); return "{}" }()
        case "cheonjiin": host.cheonjiin(argument)
        case "cheonjiinPunctuation": host.cheonjiinPunctuation()
        case "cheonjiinNext": host.cheonjiinNext()
        case "englishWord": host.englishWord(argument)
        case "contraction": host.contraction(argument)
        case "calculation": host.calculation(argument)
        case "glide": host.glide(argument)
        case "glidePinyin": host.glidePinyin(argument)
        default: "{}"
        }
    }
}
#endif
