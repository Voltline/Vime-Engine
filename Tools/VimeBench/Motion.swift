import Foundation
@testable import VimeCore

// Two adjacent painted keys, confirmed synthetic taps only. Probe horizontal drift.
@main struct Motion {
    typealias Calibration = KeyHitCalibration
    static func main() {
        let keys: [Character] = ["f","g"]
        let boxes = [0.0,1.2].map { CGRect(x:$0,y:0,width:1,height:1) }
        print("scenario,user,method,n,errors,rescued,broken,anchor_changes")
        for scenario in ["stable","reverse","center"] {
            for user in 1...32 {
                var state = UInt64(user)
                func draw() -> Double {
                    state = state &* 6364136223846793005 &+ 1
                    return Double(state >> 32) / 4294967296
                }
                let bias = (user.isMultiple(of:2) ? 1.0 : -1.0) * (0.12 + draw()*0.16)
                let history = Calibration(directory:nil), other = Calibration(directory:nil)
                var short = Calibration(directory:nil)
                var recent = [Double]()
                var counts = Array(repeating:[0,0,0,0],count:4)
                for i in 0..<800 {
                    let target = draw() < 0.5 ? 0 : 1
                    let shift = i < 400 || scenario == "stable" ? bias : (scenario == "reverse" ? -bias : 0)
                    let noise = sqrt(-2 * log(max(draw(),1e-12))) * cos(2 * .pi * draw()) * 0.22
                    let point = CGPoint(x:boxes[target].midX + shift + noise,y:0.5)
                    let raw = point.x < 1.1 ? 0 : 1
                    let anchor = Calibration.isInRawKeyAnchorZone(point:point,body:boxes[raw])
                    func choose(_ memory: Calibration) -> Int {
                        if anchor { return raw }
                        func score(_ j:Int) -> Double {
                            Calibration.spatialLogLikelihood(point:point,body:boxes[j],
                                model:memory.effectiveModel(for:keys[j],in:.portrait))
                        }
                        return score(1-raw) > score(raw) ? 1-raw : raw
                    }
                    let baseline = choose(history)
                    if i >= 400 {
                        for (j,pick) in [raw,baseline,choose(other),choose(short)].enumerated() {
                            if pick != target { counts[j][0] += 1 }
                            if pick == target && baseline != target { counts[j][1] += 1 }
                            if pick != target && baseline == target { counts[j][2] += 1 }
                            if anchor && pick != raw { counts[j][3] += 1 }
                        }
                    }
                    // Detect a sustained disagreement with the previous offset after confirmation.
                    let expected = short.effectiveModel(for:keys[target],in:.portrait)
                    recent.append(point.x - boxes[target].midX - expected.dx)
                    if recent.count == 16 {
                        if abs(recent.reduce(0,+)/16) > Calibration.maxOffsetDx {
                            short = Calibration(directory:nil)
                        }
                        recent.removeAll(keepingCapacity:true)
                    }
                    for learner in [history,short,other] {
                        let p = learner === other ? CGPoint(x:boxes[target].midX - shift + noise,y:0.5) : point
                        learner.learnCommittedTap(letter:keys[target],point:p,body:boxes[target],bucket:.portrait,
                                                  timestamp:Double(i+1))
                    }
                }
                for (i,method) in ["raw","current","opposite","restart"].enumerated() {
                    print("\(scenario),\(user),\(method),400," + counts[i].map(String.init).joined(separator:","))
                }
            }
        }
    }
}
