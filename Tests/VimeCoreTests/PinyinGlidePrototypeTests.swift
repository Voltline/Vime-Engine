import Foundation
import XCTest
@testable import VimeCore

/// Offline only. No client gesture recognition, user dictionary or private input.
final class PinyinGlidePrototypeTests: XCTestCase {
    // Same synthetic touch model as the app's GlideTypingTests.
    /// An iPhone-sized QWERTY: 393 pt wide, rows offset by half a key.
    nonisolated private static let layout: GlideTypingClassifier.Layout = {
        let cell: CGFloat = 39.3, pitch: CGFloat = 54
        var centers: [Character: CGPoint] = [:]
        for (row, (letters, offset)) in [("qwertyuiop", 0.0), ("asdfghjkl", 0.5), ("zxcvbnm", 1.5)].enumerated() {
            for (index, letter) in letters.enumerated() {
                centers[letter] = CGPoint(x: (CGFloat(index) + offset + 0.5) * cell, y: (CGFloat(row) + 0.5) * pitch)
            }
        }
        return .init(centers: centers, keySize: CGSize(width: cell - 6, height: 42))
    }()

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            var x = state
            x ^= x >> 33; x = x &* 0xff51afd7ed558ccd; x ^= x >> 33
            return x
        }
        mutating func gaussian() -> CGFloat {
            let u = max(1e-9, Double.random(in: 0..<1, using: &self)), v = Double.random(in: 0..<1, using: &self)
            return CGFloat(sqrt(-2 * log(u)) * cos(2 * .pi * v))
        }
    }

    /// A finger's glide over a word: each key aimed at with Gaussian error
    /// (`aim` × key size), corners rounded (Catmull–Rom), jitter, touch
    /// samples about 4 pt apart.
    private static func glide(_ word: String, aim: CGFloat, using generator: inout Generator,
                              layout: GlideTypingClassifier.Layout = layout) -> [CGPoint] {
        let size = layout.keySize
        let targets = GlideLexicon.letters(of: word).map { letter -> CGPoint in
            let center = layout.centers[Int(letter)]!
            return CGPoint(x: center.x + generator.gaussian() * aim * size.width,
                           y: center.y + generator.gaussian() * aim * size.height)
        }
        let padded = [targets[0]] + targets + [targets[targets.count - 1]]
        var points: [CGPoint] = []
        for index in 1..<(padded.count - 2) {
            let (p0, p1, p2, p3) = (padded[index - 1], padded[index], padded[index + 1], padded[index + 2])
            let steps = max(2, Int(hypot(p2.x - p1.x, p2.y - p1.y) / 4))
            for step in 0..<steps {
                let t = CGFloat(step) / CGFloat(steps), t2 = t * t, t3 = t2 * t
                func spline(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - a - 3 * c + d) * t3)
                }
                points.append(CGPoint(x: spline(p0.x, p1.x, p2.x, p3.x) + generator.gaussian() * 0.8,
                                      y: spline(p0.y, p1.y, p2.y, p3.y) + generator.gaussian() * 0.8))
            }
        }
        points.append(targets[targets.count - 1])
        return points
    }

    private static let common = """
    nihao=你好 xiexie=谢谢 zaijian=再见 zaoshang=早上 wanan=晚安 pengyou=朋友 tongxue=同学 laoshi=老师
    jintian=今天 mingtian=明天 zuotian=昨天 zhoumo=周末 xiawu=下午 wanshang=晚上 shijian=时间 xianzai=现在
    kaoshi=考试 xuexi=学习 shuxue=数学 yingyu=英语 yinyue=音乐 dianying=电影 youxi=游戏 huahua=画画
    shuijiao=睡觉 paobu=跑步 youyong=游泳 sanbu=散步 luying=露营 lvxing=旅行 huoche=火车 feiji=飞机
    ditie=地铁 chepiao=车票 daohang=导航 jiudian=酒店 huijia=回家 chufa=出发 jichang=机场 lukou=路口
    kafei=咖啡 naicha=奶茶 niunai=牛奶 shuiguo=水果 pingguo=苹果 xiangjiao=香蕉 miantiao=面条 mifan=米饭
    huoguo=火锅 jidan=鸡蛋 niurou=牛肉 baozi=包子 chifan=吃饭 zaocan=早餐 wucan=午餐 wancan=晚餐
    shouji=手机 diannao=电脑 wangluo=网络 zhaopian=照片 xiaoxi=消息 gongzuo=工作 kaihui=开会 wenjian=文件
    xihuan=喜欢 kaixin=开心 piaoliang=漂亮 pengyouquan=朋友圈 tushuguan=图书馆 bingqilin=冰淇淋 xingqitian=星期天 weishenme=为什么
    meiguanxi=没关系 duibuqi=对不起 bukeqi=不客气 yihuier=一会儿 zixingche=自行车 dianyingyuan=电影院 huochezhan=火车站 xihongshi=西红柿
    zaoshanghao=早上好 xinqinghenhao=心情很好 yilupingan=一路平安 shengrikuaile=生日快乐 mingtianjian=明天见 dengyixia=等一下 chenggong=成功 gongjiaoche=公交车
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    private static let short = ["shi=是", "shu=书", "si=四", "an=安", "ang=昂"]

    func testIndependentSpellingsAgainstEnglishPrior() throws {
        guard let path = ProcessInfo.processInfo.environment["VIME_GLIDE_LEXICON"] else {
            throw XCTSkip("Set VIME_GLIDE_LEXICON")
        }
        let words = """
        pingban xiangji lanya erji youjian bianji guanggao shipin duanxin
        bianqian dianhua dianliang kaiguan denglu mima shuru pinyin jianpan
        shubiao pingmu huaping lianjie tongzhi liulanqi shurufa lanqiu zuqiu
        yumaoqiu wangqiu huaxue qixing zhaoxiang changge tianqi qingtian yintian
        xiayu xiaxue wendu yunduo xingxing yueliang taiyang qingchen bangwan
        yeye nainai jiejie gege meimei didi mama baba haizi
        xiaohai kele guozhi chaye mianbao jitui jiaozi huntun baicai
        fanqie tudou qingcai qiaokeli dangao putao xigua caomei putonghua
        jiaoshi shubao zuoye lianxi bijiben bishi qiche huochepiao chaoshi
        canting gongyuan youleyuan tushu dizhi xinxi keyi mingbai zhidao
        women nimen tamen dengdeng xiaoshi fenzhong miao zheli nali
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let decoder = GlideTypingClassifier(layout: Self.layout, lexicon: GlideLexicon(text: text))
        var rng = Generator(state: 18002)
        for noise: CGFloat in [0.10, 0.25, 0.40] {
            var wins = 0, losses = 0, before = 0, after = 0, beforeThree = 0, afterThree = 0
            for _ in 0..<10 {
                for word in words {
                    let path = Self.glide(word, aim: noise, using: &rng)
                    let old = decoder.candidates(for: path).map(\.text)
                    let new = decoder.pinyinCandidates(for: path).map(\.text)
                    if old.first == word { before += 1 }
                    if new.first == word { after += 1 }
                    if old.prefix(3).contains(word) { beforeThree += 1 }
                    if new.prefix(3).contains(word) { afterThree += 1 }
                    if old.first == word && new.first != word { losses += 1 }
                    if old.first != word && new.first == word { wins += 1 }
                }
            }
            print("GLIDE CHECK", noise, words.count * 10, before, after, beforeThree, afterThree, wins, losses)
            if noise <= 0.25 { XCTAssertGreaterThanOrEqual(after, before) }
        }
    }

    func testNoisyGlides() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["VIME_GLIDE_LEXICON"] else { throw XCTSkip("Set VIME_GLIDE_LEXICON") }
        let data = try XCTUnwrap(env["VIME_RIME_DATA"])
        let output = try XCTUnwrap(env["VIME_GLIDE_CSV"])
        try await Self.measure(path: path, data: data, output: output)
    }

    private static func measure(path: String, data: String, output: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: root,
                                resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!),
                                permitsLearning: false)
        let clock = { ProcessInfo.processInfo.systemUptime * 1000 }
        let start = clock()
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let lexicon = GlideLexicon(text: text)
        let decoder = GlideTypingClassifier(layout: layout, lexicon: lexicon)
        _ = lexicon.count  // Include lazy bucket construction.
        let initMS = clock() - start
        let words = Set(text.split(separator: "\n").map { String($0.prefix { $0 != "\t" }) })
        XCTAssertEqual(lexicon.count, words.count)
        XCTAssertTrue(short.allSatisfy { words.contains(String($0.prefix { $0 != "=" })) })
        let t = clock()
        XCTAssertEqual(engine.sendAndWait(.type("ni")).input, "ni")
        print("GLIDE init \(lexicon.count) lexiconMS \(initMS) rimeMS \(clock() - t)")
        var generator = Generator(state: 18001)
        var csv = "group,aim,target,covered,rank,hanRank,inPool,choices,top,decode,lookup,total,points\n"
        for (group, items, repeats) in [("common", common, 10), ("short", short, 60), ("drift", common, 20),
                                        ("unsupported", ["nh=你好", "xh=喜欢", "xx=谢谢", "zj=再见", "wsm=为什么", "sj=手机"], 20)] {
            for noise in (group == "drift" ? [25] : [10, 25, 40]) {
                for day in 0..<repeats {
                    for item in items {
                        let pair = item.components(separatedBy: "=")
                        let spelling = pair[0], target = pair[1]
                        var points = glide(spelling, aim: CGFloat(noise) / 100, using: &generator)
                        if group == "drift" {
                            // Twenty blocks, from one hand bias to the opposite.
                            let dx = (CGFloat(day) / CGFloat(repeats - 1) - 0.5) * layout.keySize.width * 0.6
                            points = points.map { CGPoint(x: $0.x + dx, y: $0.y + 0.12 * layout.keySize.height) }
                        }
                        let begin = clock()
                        let best = decoder.pinyinCandidates(for: points).map(\.text)
                        let decoded = clock()
                        let rows: [(spelling: String, candidates: [RimeCandidate])] = await withCheckedContinuation { c in
                            engine.lookUp(best, limit: 4, isCancelled: { false }) { c.resume(returning: $0) }
                        }
                        let end = clock()
                        let rank = best.firstIndex(of: spelling).map { $0 + 1 } ?? 0
                        let han = rows.first { $0.spelling == best.first }?.candidates.filter(\.coversInput) ?? []
                        let hanRank = han.firstIndex { $0.text == target }.map { $0 + 1 } ?? 0
                        let found = rows.contains { $0.candidates.contains { $0.coversInput && $0.text == target } }
                        let label = best.first.map { ["shi","shu","si","an","ang"].contains($0) ? $0 : "other" } ?? "empty"
                        csv += "\(group),\(noise),\(spelling),\(words.contains(spelling) ? 1 : 0),\(rank),\(hanRank),\(found ? 1 : 0),\(best.count),\(label),"
                        csv += "\(decoded - begin),\(end - decoded),\(end - begin),\(points.count)\n"
                    }
                }
                XCTAssertEqual(engine.sendAndWait(.setCandidateLimit(60)).input, "ni")
            }
        }
        try csv.write(toFile: output, atomically: true, encoding: .utf8)
    }
}

extension PinyinGlidePrototypeTests {
    @MainActor private func makeSession() throws -> ChineseInputSession {
        guard let data = ProcessInfo.processInfo.environment["VIME_RIME_DATA"] else { throw XCTSkip("Requires Rime") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: root,
                                resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!),
                                permitsLearning: false)
        return ChineseInputSession(engine: engine, exclusionsApply: { false })
    }

    @MainActor private func send(_ word: String, to session: ChineseInputSession, vocabulary: String? = nil) {
        var generator = Generator(state: 37)
        session.glidePinyin(Self.glide(word, aim: 0, using: &generator), layout: Self.layout,
                            lexicon: GlideLexicon(text: vocabulary ?? "\(word)\t200\n"))
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(4))
        }
        XCTFail("Timed out waiting for pinyin glide")
    }

    @MainActor func testQueuedWordsAndTapThenDelete() async throws {
        let s = try makeSession()
        send("nihao", to: s)
        send("xiexie", to: s)
        try await waitUntil { s.raw == "nihao'xiexie" && s.candidatesAreCurrent }
        XCTAssertEqual(s.backspace(), [])
        XCTAssertEqual(s.raw, "nihao")
        _ = s.type("m")
        _ = s.backspace()
        try await waitUntil { s.raw == "nihao" && s.candidatesAreCurrent }
        XCTAssertEqual(s.backspace(), [])
        XCTAssertFalse(s.isComposing)
        _ = s.type("wo")
        send("xihuan", to: s)
        try await waitUntil { s.raw == "wo'xihuan" && s.candidatesAreCurrent }
        XCTAssertEqual(s.backspace(), [])
        XCTAssertEqual(s.raw, "wo")
    }

    @MainActor func testPendingGestureCancellationAndLayout() async throws {
        let s = try makeSession()
        send("nihao", to: s)
        XCTAssertEqual(s.backspace(), [])
        send("nihao", to: s)
        s.reset(preservingContext: false)
        send("nihao", to: s)
        for layout in [ChineseKeyboardLayout.shuangpin, .nineKey, .bopomofo, .jyutping, .wubi, .cangjie, .quick] {
            s.setChineseLayout(layout)
            XCTAssertFalse(s.acceptsPinyinGlide)
        }
        s.setChineseLayout(.fullPinyin)
        send("xiexie", to: s)
        _ = s.type("shi")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(s.raw, "shi")
    }

    @MainActor func testSpaceAndAlternatives() async throws {
        let s = try makeSession()
        var edits: [KeyboardEdit] = []
        s.onCommittedEdits = { edits += $0.edits }
        send("nihao", to: s)
        XCTAssertEqual(s.space(), [])
        try await waitUntil { !edits.isEmpty }
        XCTAssertEqual(edits, [.insert("你好")])
        edits = []
        send("shi", to: s, vocabulary: "shi\t193\nsi\t320\nshu\t329\n")
        try await waitUntil { s.candidatesAreCurrent && s.raw == "shi" }
        let alt = try XCTUnwrap(s.candidatePresentations.first { $0.annotation == "si" })
        edits += s.chooseCandidate(try XCTUnwrap(alt.selectionToken))
        try await waitUntil { !edits.isEmpty }
        XCTAssertEqual(edits, [.insert(alt.text)])
        XCTAssertFalse(s.isComposing)
    }

    @MainActor func testWarmModelAndTraditional() async throws {
        guard let path = ProcessInfo.processInfo.environment["M4_MODEL_BUNDLE"] else { throw XCTSkip("Requires model") }
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: path)))
        _ = try model.scores(context: "", candidates: ["早餐", "出门"])
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        JapaneseCandidateWorker.modelQueue.sync { storage.useChinese(model) }
        defer { JapaneseCandidateWorker.modelQueue.sync { storage.release() } }
        let s = try makeSession()
        s.setChineseLanguageModel(true)
        s.setTraditionalChinese(true)
        send("xiexie", to: s)
        try await waitUntil { s.candidatesAreCurrent && s.raw == "xiexie" }
        XCTAssertTrue(s.candidatePresentations.contains { $0.text == "謝謝" })
        _ = s.backspace()
        send("shi", to: s, vocabulary: "shi\t193\nsi\t320\nshu\t329\n")
        try await waitUntil { s.candidatesAreCurrent && s.raw == "shi" }
        XCTAssertTrue(s.candidatePresentations.contains { $0.annotation == "si" })
    }
}

extension PinyinGlidePrototypeTests {
    @MainActor func testSpaceKeepsConfirmedGlideBeforeNextTapOrGesture() async throws {
        for nextIsGlide in [false, true] {
            let session = try makeSession()
            var edits: [KeyboardEdit] = []
            session.onCommittedEdits = { edits += $0.edits }
            send("nihao", to: session)
            edits += session.space()
            if nextIsGlide { send("xiexie", to: session) } else { edits += session.type("m") }
            try await waitUntil { !session.hasPendingGlide && session.candidatesAreCurrent }
            XCTAssertEqual(edits, [.insert("你好")])
            XCTAssertEqual(session.raw, nextIsGlide ? "xiexie" : "m")
        }
    }

    @MainActor func testResetCancelsInputQueuedAfterGlideSpace() async throws {
        let session = try makeSession()
        var edits: [KeyboardEdit] = []
        session.onCommittedEdits = { edits += $0.edits }
        send("nihao", to: session)
        edits += session.space()
        edits += session.type("m")
        session.reset(preservingContext: false)
        send("xiexie", to: session)
        try await waitUntil { !session.hasPendingGlide && session.candidatesAreCurrent }
        XCTAssertEqual(session.raw, "xiexie")
        XCTAssertTrue(edits.isEmpty)
    }

    @MainActor func testRemovedShortcutCannotCommitFromOldList() async throws {
        let session = try makeSession()
        ChineseSystemLexicon.update(replacements: [("nihao", "早上好呀")], contacts: [])
        defer { ChineseSystemLexicon.clear() }
        _ = session.type("nihao")
        try await waitUntil { session.candidatesAreCurrent && session.candidatePresentations.first?.text == "早上好呀" }
        let token = try XCTUnwrap(session.candidatePresentations.first?.selectionToken)
        ChineseSystemLexicon.clear()
        XCTAssertEqual(session.chooseCandidate(token), [])
        XCTAssertFalse(session.stripPresentations.contains { $0.text == "早上好呀" })
    }
}
