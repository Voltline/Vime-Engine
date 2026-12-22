import Foundation
@testable import VimeCore

// Diagnostic only. The histories and alternatives are synthetic. No prompts from a device.
@main struct Expression {
    static func main() throws {
        let model = try ChineseLanguageModel(bundle: Bundle(path: ProcessInfo.processInfo.environment["VIME_RESOURCES"]!)!)
        let histories = [
            ("午饭吃过啦。下午去看书吧。", "午餐已用毕。下午计划阅读。"),
            ("到家了呀。明儿一起跑步呗。", "已经到家。明日可一起跑步。"),
            ("刚买了花儿。真好看呀。", "刚购入鲜花。十分美观。"),
            ("咱们周末爬山吧。带点水哦。", "周末拟去登山。请携带饮水。")
        ]
        let pairs = [
            ("你好呀","您好"),("谢啦","感谢您"),("没事儿","无妨"),("好嘞","好的"),
            ("等会儿","请稍候"),("回头见","再会"),("晓得啦","已知悉"),("没问题呀","可以"),
            ("啥时候","何时"),("咋办呢","如何处理"),("在哪儿","在何处"),("为啥","为何"),
            ("麻烦啦","有劳您"),("对不住","抱歉"),("不用谢啦","不必客气"),("辛苦啦","辛苦您了"),
            ("这就来","即刻前往"),("改天吧","另择日期"),("搞定啦","已完成"),("我瞅瞅","我看一下"),
            ("快点儿","请尽快"),("别急呀","请勿着急"),("慢点走哦","请慢行"),("早点睡吧","请早些休息")
        ]
        print("pair,history,neutral,casual,formal")
        for (i, pair) in pairs.enumerated() {
            func margin(_ context: String) throws -> Double {
                let scores = try model.scores(context:context,candidates:[pair.0,pair.1])
                precondition(scores.count == 2 && scores.allSatisfy { $0.isFinite })
                return scores[0] - scores[1]
            }
            let neutral = try margin("")
            for (j,h) in histories.enumerated() {
                print("\(i),\(j),\(neutral),\(try margin(h.0)),\(try margin(h.1))")
            }
        }
    }
}
