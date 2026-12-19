#if VIME_EVAL && os(macOS)
import Foundation
import XCTest
@testable import VimeCore

/// The Chinese eval on the Mac, without a phone: the app's eval.sh --mac
/// builds the tests with VIME_EVAL and runs this test once per shard, with
/// VIME_RESOURCES naming the app's resource folder. It talks to
/// eval_client.py like the phone's runner (Vime/Testing/ZhEvalRunner.swift):
/// GET job, POST each result, POST an event to finish.
final class HeadlessEvalTests: XCTestCase {
    // Not testRun: XCTest has a testRun property, and the selector clashes.
    func testShard() throws {
        try MainActor.assumeIsolated { try Self.runEval() }
    }

    @MainActor private static func runEval() throws {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["VIMEEVAL_SERVER"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Run through the app's Scripts/eval.sh --mac")
        }
        let link = Link(server: server, shard: env["VIMEEVAL_SHARD"] ?? "0", token: env["VIMEEVAL_TOKEN"] ?? "")
        do {
            let job = try XCTUnwrap(link.job(), "no job from \(server)")
            let knobs = try ChineseEvaluation.run(job: job, event: { link.send("event", $0) }, post: { data in
                guard link.post(data) else { throw Failure.post }
            }, progress: { _, _ in }, emit: { _ in })
            link.send("event", ["finished": true, "knobs": knobs])
        } catch {
            link.send("event", ["error": String(describing: error)])
            throw error
        }
    }

    enum Failure: Error { case post }

    /// The connection to eval_client.py, on this Mac: plain blocking requests.
    final class Link: @unchecked Sendable {
        let server: URL, shard: String, token: String
        private let session: URLSession = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            return URLSession(configuration: configuration)
        }()

        init(server: URL, shard: String, token: String) { (self.server, self.shard, self.token) = (server, shard, token) }

        private func call(_ path: String, body: Data? = nil) -> Data? {
            var components = URLComponents(url: server.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            components.queryItems = [URLQueryItem(name: "shard", value: shard), URLQueryItem(name: "token", value: token)]
            var request = URLRequest(url: components.url!)
            if let body { request.httpMethod = "POST"; request.httpBody = body }
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var result: Data?
            session.dataTask(with: request) { data, response, _ in
                if (response as? HTTPURLResponse)?.statusCode == 200 { result = data ?? Data() }
                done.signal()
            }.resume()
            done.wait()
            return result
        }

        func job() throws -> [String: Any]? {
            try call("job").flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }

        func post(_ line: Data) -> Bool {
            for attempt in 0..<3 {
                if call("result", body: line) != nil { return true }
                Thread.sleep(forTimeInterval: Double(attempt + 1))
            }
            return false
        }

        func send(_ path: String, _ event: [String: Any]) {
            if let body = try? JSONSerialization.data(withJSONObject: event) { _ = call(path, body: body) }
        }
    }
}
#endif
