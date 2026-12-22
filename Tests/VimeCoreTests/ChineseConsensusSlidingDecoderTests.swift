import Foundation
import XCTest
@testable import VimeCore

final class ChineseConsensusSlidingDecoderTests: XCTestCase {
    private static let sampleLexicon = ChinesePinyinLexicon(lines: """
    你\tni
    好\thao
    我\two
    们\tmen
    中\tzhong
    国\tguo
    人\tren
    明\tming
    天\ttian
    见\tjian
    面\tmian
    西\txi
    安\tan
    """)!

    func testMinSyllableCutsFullInitialsAndApostrophe() {
        let validSyls = Self.sampleLexicon.syllables
        var validInits = Set<[UInt8]>()
        for syl in validSyls where !syl.isEmpty {
            validInits.insert([syl[0]])
            if syl.count >= 2 {
                let p2 = Array(syl.prefix(2))
                if p2 == [122, 104] || p2 == [99, 104] || p2 == [115, 104] {
                    validInits.insert(p2)
                }
            }
        }
        // Full syllables: "women" -> "wo" (2) + "men" (5)
        XCTAssertEqual(
            ChineseConsensusSlidingDecoder.minSyllableCuts(keys: "women", validSyllables: validSyls, validInitials: validInits),
            [2, 5]
        )
        // Initials with zh: "zhgr" -> "zh" (2), "g" (3), "r" (4)
        XCTAssertEqual(
            ChineseConsensusSlidingDecoder.minSyllableCuts(keys: "zhgr", validSyllables: validSyls, validInitials: validInits),
            [2, 3, 4]
        )
        // Apostrophe separator: "xi'an" -> "xi" (2), "an" (5)
        XCTAssertEqual(
            ChineseConsensusSlidingDecoder.minSyllableCuts(keys: "xi'an", validSyllables: validSyls, validInitials: validInits),
            [2, 5]
        )
    }

    func testAlignCharsToKeysFullAndAbbreviated() {
        XCTAssertEqual(
            ChineseConsensusSlidingDecoder.alignCharsToKeys(keys: "womenmingtianjianmian", output: "我们明天见面", lexicon: Self.sampleLexicon),
            [2, 5, 9, 13, 17, 21]
        )
        XCTAssertEqual(
            ChineseConsensusSlidingDecoder.alignCharsToKeys(keys: "wmmtjm", output: "我们明天见面", lexicon: Self.sampleLexicon),
            [1, 2, 3, 4, 5, 6]
        )
        XCTAssertEqual(
            ChineseConsensusSlidingDecoder.alignCharsToKeys(keys: "xi'an", output: "西安", lexicon: Self.sampleLexicon),
            [2, 5]
        )
    }

    func testLogAddExpNumericalStability() {
        let a = -2.0
        let b = -2.0
        XCTAssertEqual(ChineseConstrainedGeneration.logAddExp(a, b), -2.0 + log(2.0), accuracy: 1e-12)
        XCTAssertEqual(ChineseConstrainedGeneration.logAddExp(-.infinity, -3.5), -3.5, accuracy: 1e-12)
        XCTAssertEqual(ChineseConstrainedGeneration.logAddExp(-1000.0, -1.0), -1.0, accuracy: 1e-12)
    }

    func testFrozenProductionPolicyDefaults() {
        let p = ChineseConsensusSlidingDecoder.Policy.incKLR2ConsS7()
        XCTAssertEqual(p.endMode, .contOrEos(contID: 37, contBias: -0.6))
        XCTAssertEqual(p.maxActiveSyllables, 7)
        XCTAssertEqual(p.minLookaheadSyllables, 3)
        XCTAssertEqual(p.commitMargin, 0.8, accuracy: 1e-12)
        XCTAssertFalse(p.allowForcedCommit)
        XCTAssertTrue(p.warmBeam)
        XCTAssertEqual(p.warmTailSyllables, 3)
        XCTAssertEqual(p.warmKeep, 5)
        XCTAssertEqual(p.freeKeep, 2)
        XCTAssertEqual(p.hysteresisEta, 0.6, accuracy: 1e-12)
        XCTAssertEqual(p.rescoreWeight, 1.6, accuracy: 1e-12)
        XCTAssertEqual(p.beam, 16)
        XCTAssertEqual(p.topk, 10)
    }

    /// End-to-end Core ML INT8 verification on Mac against the 36 trajectories
    /// and 10 cross-commit-boundary backspace cases from the inc-kl-r2 handoff.
    /// Runs only when `VIME_INC20M_VERIFY=1` and the required path env vars are set.
    func testCoreMLIncrementalTrajectoriesAndBackspace() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["VIME_INC20M_VERIFY"] == "1",
              let resourcesPath = env["VIME_INC20M_RESOURCES"],
              let rimePath = env["VIME_INC20M_RIME"],
              let fixturesPath = env["VIME_INC20M_FIXTURES"],
              let tokenizerPath = env["VIME_INC20M_TOKENIZER"] else {
            throw XCTSkip("Set VIME_INC20M_VERIFY=1 with VIME_INC20M_RESOURCES, VIME_INC20M_RIME, VIME_INC20M_FIXTURES, and VIME_INC20M_TOKENIZER to run Core ML INT8 incremental trajectory verification")
        }

        let resURL = URL(fileURLWithPath: resourcesPath)
        let rimeURL = URL(fileURLWithPath: rimePath)
        let fixturesURL = URL(fileURLWithPath: fixturesPath)

        // Create a temporary bundle dir combining model resources + tokenizer.
        let tmpBundleURL = FileManager.default.temporaryDirectory.appendingPathComponent("Inc20MVerify-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpBundleURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpBundleURL) }

        for item in try FileManager.default.contentsOfDirectory(at: resURL, includingPropertiesForKeys: nil) {
            let destName = item.lastPathComponent == "VimeLMManifestZhKVBatchV4-fp32kv.json"
                ? "VimeLMManifestZhV2KVBatchV4-fp32kv.json"
                : item.lastPathComponent
            try FileManager.default.createSymbolicLink(
                at: tmpBundleURL.appendingPathComponent(destName),
                withDestinationURL: item
            )
        }
        let tokSrc = URL(fileURLWithPath: tokenizerPath)
        try FileManager.default.createSymbolicLink(
            at: tmpBundleURL.appendingPathComponent("VimeChineseTokenizerV1.model"),
            withDestinationURL: tokSrc
        )
        guard let bundle = Bundle(url: tmpBundleURL) else {
            XCTFail("Failed to open temporary bundle")
            return
        }

        let model = try ChineseLanguageModel(bundle: bundle, version: .v2, preload: true)
        let contID = ChineseConsensusSlidingDecoder.resolveContID(tokenizer: model.tokenizer)
        XCTAssertEqual(contID, 37, "Expected CONT_ID == 37 for <0x1D>")

        guard let lexicon = ChinesePinyinLexicon(table: rimeURL.appendingPathComponent("vime_pinyin.table.bin")) else {
            XCTFail("Failed to load vime_pinyin.table.bin")
            return
        }
        let vocabulary = ChineseConstrainedGeneration.Vocabulary(
            tokenizer: model.tokenizer, size: model.batch.vocabularySize, lexicon: lexicon
        )
        let generator = ChineseSentenceGeneration.Storage.Generator(
            mode: .task, model: ChineseKVGenerator(batch: model.batch),
            tokenizer: model.tokenizer, vocabulary: vocabulary, lexicon: lexicon
        )

        // 1. Verify 36 trajectories x 2 policies (inc_kl_r2_cons_s6, inc_kl_r2_cons_s7)
        let trajData = try String(contentsOf: fixturesURL.appendingPathComponent("trajectories.jsonl"), encoding: .utf8)
        let wantedPolicies: [String: ChineseConsensusSlidingDecoder.Policy] = [
            "inc_kl_r2_cons_s6": .incKLR2ConsS6(),
            "inc_kl_r2_cons_s7": .incKLR2ConsS7(),
        ]
        var totalSteps = 0
        var matchedTop1 = 0
        var matchedFinal = 0
        var totalTraj = 0
        for line in trajData.split(separator: "\n") where !line.isEmpty {
            let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            guard let pname = obj["policy"] as? String, let policy = wantedPolicies[pname],
                  let context = obj["context"] as? String,
                  let steps = obj["steps"] as? [[String: Any]] else { continue }
            let decoder = ChineseConsensusSlidingDecoder(
                generator: generator, scorer: model, policy: policy, baseContext: context
            )
            var lastPred = ""
            var lastExp = ""
            for st in steps {
                let keys = st["keys"] as! String
                let expTop1 = st["top1"] as! String
                let out = try decoder.step(rawKeys: keys)
                totalSteps += 1
                if out.top1 == expTop1 { matchedTop1 += 1 }
                lastPred = out.top1
                lastExp = expTop1
            }
            totalTraj += 1
            if lastPred == lastExp { matchedFinal += 1 }
        }
        let stepRate = Double(matchedTop1) / Double(max(1, totalSteps))
        print("COREML_INC20M_TRAJ: trajectories=\(totalTraj) steps=\(totalSteps) top1_match=\(matchedTop1) (\(String(format: "%.2f%%", stepRate * 100))) final_match=\(matchedFinal)/\(totalTraj)")
        XCTAssertGreaterThanOrEqual(stepRate, 0.95, "Core ML INT8 per-key Top-1 match should be >= 95%")

        // 2. Verify 10 cross-commit-boundary backspace rollback cases (10/10 exact self-consistency)
        let bsData = try String(contentsOf: fixturesURL.appendingPathComponent("backspace_cases.jsonl"), encoding: .utf8)
        var bsTotal = 0
        var bsExact = 0
        for line in bsData.split(separator: "\n") where !line.isEmpty {
            let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            let pname = obj["policy"] as? String ?? "inc_kl_r2_cons_s6"
            let policy = wantedPolicies[pname] ?? .incKLR2ConsS6()
            let context = obj["context"] as? String ?? ""
            let events = obj["sequence"] as! [[String: Any]]

            // Run with backspace sequence
            let bsDecoder = ChineseConsensusSlidingDecoder(
                generator: generator, scorer: model, policy: policy, baseContext: context
            )
            var lastKeys = ""
            var lastBSPred = ""
            var sawCommitBeforeBS = false
            for ev in events {
                let keys = ev["keys"] as! String
                let out = try bsDecoder.step(rawKeys: keys)
                if !out.committedText.isEmpty { sawCommitBeforeBS = true }
                lastKeys = keys
                lastBSPred = out.top1
            }

            // Run direct typing of final key sequence from scratch (prefix by prefix)
            let directDecoder = ChineseConsensusSlidingDecoder(
                generator: generator, scorer: model, policy: policy, baseContext: context
            )
            var directPred = ""
            var prefix = ""
            for ch in lastKeys {
                prefix.append(ch)
                directPred = try directDecoder.step(rawKeys: prefix).top1
            }
            bsTotal += 1
            if lastBSPred == directPred && bsDecoder.committedText == directDecoder.committedText && bsDecoder.committedKeyPos == directDecoder.committedKeyPos {
                bsExact += 1
            } else {
                print("BS_MISMATCH: id=\(obj["id"] ?? "") bs=(\(lastBSPred), \(bsDecoder.committedText), \(bsDecoder.committedKeyPos)) direct=(\(directPred), \(directDecoder.committedText), \(directDecoder.committedKeyPos)) sawCommit=\(sawCommitBeforeBS)")
            }
        }
        print("COREML_INC20M_BACKSPACE: exact=\(bsExact)/\(bsTotal)")
        XCTAssertEqual(bsExact, bsTotal, "All backspace rollback cases must match direct typing 100%")
    }
}
