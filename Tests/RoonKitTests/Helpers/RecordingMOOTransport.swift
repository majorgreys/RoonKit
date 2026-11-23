import Foundation
@testable import RoonKit

/// Drives a MockMOOSocket-backed MOOTransport through a scripted, ordered
/// request/response sequence. Each scripted entry matches by request path
/// and supplies the COMPLETE/CONTINUE body the transport should reply with.
///
/// Use from inside a `Task` racing against the call under test:
///
///     let scripter = MOOScripter(socket: mock, transport: transport)
///     let task = Task { try await scripter.run([
///         .reply(path: "com.roonlabs.browse:1/browse", with: searchBrowseJSON),
///         .reply(path: "com.roonlabs.browse:1/load",   with: searchLoadJSON),
///         ...
///     ]) }
///     let result = try await sut.searchAndPlay(...)
///     try await task.value
struct MOOScriptStep {
    let expectedPath: String
    let body: Data
    let status: String
    let verb: MOOMessage.Verb

    static func reply(
        path: String,
        with body: Data,
        status: String = "Success",
        verb: MOOMessage.Verb = .complete
    ) -> MOOScriptStep {
        MOOScriptStep(expectedPath: path, body: body, status: status, verb: verb)
    }
}

final class MOOScripter {
    typealias Step = MOOScriptStep

    private let socket: MockMOOSocket
    private(set) var observedRequests: [MOOMessage] = []

    init(socket: MockMOOSocket) {
        self.socket = socket
    }

    /// Runs the script: for each step, waits until a matching outbound REQUEST
    /// has been observed on the socket, then delivers the scripted reply.
    /// Polls the mock's `allSent()` because `firstSentFrame()` only reports
    /// the very first frame.
    func run(_ steps: [MOOScriptStep]) async throws {
        var nextIndex = 0
        var deliveredCount = 0
        // Time-bound the script so a missing send doesn't hang the test forever.
        let deadline = Date().addingTimeInterval(5.0)
        while deliveredCount < steps.count {
            if Date() > deadline {
                throw NSError(domain: "MOOScripter", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Timed out waiting for request matching '\(steps[deliveredCount].expectedPath)'. Got \(observedRequests.count) requests so far."
                ])
            }
            let sent = await socket.allSent()
            while nextIndex < sent.count {
                let parsed = try MOOMessage.parse(sent[nextIndex])
                observedRequests.append(parsed)
                nextIndex += 1
            }
            let step = steps[deliveredCount]
            if let match = observedRequests.dropFirst(deliveredCount).first(where: {
                $0.verb == .request && $0.path == step.expectedPath
            }), let id = match.requestId {
                let reply = MOOMessage(
                    verb: step.verb,
                    path: step.status,
                    requestId: id,
                    contentType: "application/json",
                    body: step.body
                )
                await socket.deliver(reply.encode())
                deliveredCount += 1
            } else {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
        }
    }
}
