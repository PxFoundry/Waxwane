import Foundation

/// A JSON-RPC connection to Codex.
public protocol CodexRPC: Sendable {
    func call<P: Encodable & Sendable, R: Decodable & Sendable>(_ method: String, params: P) async throws -> R
    func close() async
}

/// Talks JSON-RPC to a `codex app-server` child over its stdin and stdout, one message per line.
///
/// Responses are matched to requests by `id`; notifications and server requests are ignored. An error
/// response with a null `id` fails every call waiting, since the server couldn't say which it answers.
///
/// The child is terminated by `close()`, when a write to it fails, and when `connect` fails. A call
/// that times out or whose task is cancelled fails alone; the caller then closes the client as usual.
/// Every error a call throws is a `WaxwaneError`, except `CancellationError`.
public actor CodexAppServerClient: CodexRPC {
    private static let exitedError = WaxwaneError.rpc(code: -1, message: "codex app-server exited")

    private struct Pending {
        var continuation: CheckedContinuation<Data, any Error>
        var timer: Task<Void, Never>
    }

    private let process: any SpawnedProcess
    private let timeout: Duration
    private var nextID = 1
    private var pending: [Int: Pending] = [:]
    private var reader: Task<Void, Never>?
    /// Set once the child has exited or been terminated; later calls fail with it.
    private var finished: WaxwaneError?

    private init(process: any SpawnedProcess, timeout: Duration) {
        self.process = process
        self.timeout = timeout
    }

    /// Spawns `codex app-server` and completes the `initialize` handshake.
    ///
    /// - Parameters:
    ///   - codexHome: The Codex home to use; nil leaves Codex on its default `~/.codex`.
    ///   - environment: The child's complete environment, normally `ExecutableLocating.childEnvironment`.
    ///   - timeout: How long each call, `initialize` included, may wait for its response.
    public static func connect(
        spawner: any ProcessSpawning,
        codex: URL,
        codexHome: URL?,
        environment: [String: String],
        clientVersion: String,
        timeout: Duration = .seconds(15)
    ) async throws -> CodexAppServerClient {
        var environment = environment
        if let codexHome {
            environment["CODEX_HOME"] = codexHome.path(percentEncoded: false)
        }
        let process = try spawner.spawn(
            Command(executable: codex, arguments: ["app-server"], environment: environment, stopsProcessGroup: true))
        let client = CodexAppServerClient(process: process, timeout: timeout)
        await client.startReading()
        do {
            let params = InitializeParams(clientInfo: .init(name: "waxwane", version: clientVersion))
            let _: IgnoredResult = try await client.call("initialize", params: params)
            try await client.notify("initialized")
        } catch {
            await client.close()
            throw error
        }
        return client
    }

    public func call<P: Encodable & Sendable, R: Decodable & Sendable>(
        _ method: String, params: P
    ) async throws -> R {
        let id = nextID
        nextID += 1
        let line = try Self.encode(Request(id: id, method: method, params: params))
        let data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                send(line, id: id, continuation: continuation)
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        do {
            return try JSONDecoder().decode(Response<R>.self, from: data).result
        } catch {
            // The full description names the field that didn't decode.
            throw WaxwaneError.decoding("codex \(method): \(error)")
        }
    }

    public func close() async {
        shutDown(failingWith: Self.exitedError)
        await process.waitForShutdown()
    }

    // MARK: Private

    /// Registers the call before writing it, so even an immediate response finds its caller.
    private func send(_ line: String, id: Int, continuation: CheckedContinuation<Data, any Error>) {
        if let finished {
            continuation.resume(throwing: finished)
            return
        }
        // A cancellation that came before the call was registered had nothing to cancel.
        if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
            return
        }
        let timeout = timeout
        let timer = Task {
            guard (try? await Task.sleep(for: timeout)) != nil else { return }
            self.timeOut(id)
        }
        pending[id] = Pending(continuation: continuation, timer: timer)
        do {
            try process.writeLine(line)
        } catch {
            shutDown(failingWith: Self.writeFailure(error))
        }
    }

    private func notify(_ method: String) throws {
        if let finished { throw finished }
        let line = try Self.encode(Notification(method: method))
        do {
            try process.writeLine(line)
        } catch {
            let failure = Self.writeFailure(error)
            shutDown(failingWith: failure)
            throw failure
        }
    }

    /// A child that can't be written to is no use, so its connection is shut down with this error.
    private static func writeFailure(_ error: any Error) -> WaxwaneError {
        error as? WaxwaneError ?? .commandFailed(command: "codex app-server", message: error.localizedDescription)
    }

    private func startReading() {
        let lines = process.stdoutLines
        reader = Task {
            for await line in lines {
                self.receive(line)
            }
            self.shutDown(failingWith: Self.exitedError)
        }
    }

    private func receive(_ line: String) {
        let data = Data(line.utf8)
        // Messages with a `method` are notifications or requests from the server, not responses.
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.method == nil else { return }
        let failure = header.error.map { WaxwaneError.rpc(code: $0.code, message: $0.message ?? "") }
        switch (header.id, failure) {
        case (let id?, let failure?):
            resume(id, with: .failure(failure))
        case (let id?, nil):
            resume(id, with: .success(data))
        case (nil, let failure?):
            for id in pending.keys { resume(id, with: .failure(failure)) }
        case (nil, nil):
            return
        }
    }

    private func timeOut(_ id: Int) {
        resume(id, with: .failure(WaxwaneError.timeout))
    }

    private func cancel(_ id: Int) {
        resume(id, with: .failure(CancellationError()))
    }

    /// Terminates the child and fails every outstanding call. Safe to call more than once.
    private func shutDown(failingWith error: WaxwaneError) {
        if finished == nil {
            finished = error
            process.terminate()
        }
        reader?.cancel()
        for id in pending.keys {
            resume(id, with: .failure(error))
        }
    }

    /// Resumes and forgets the call waiting on `id`, if there is one; so each call resumes exactly once.
    private func resume(_ id: Int, with result: Result<Data, any Error>) {
        guard let call = pending.removeValue(forKey: id) else { return }
        call.timer.cancel()
        call.continuation.resume(with: result)
    }

    private static func encode(_ message: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: try encoder.encode(message), as: UTF8.self)
    }
}

// MARK: Wire format

private struct Request<P: Encodable>: Encodable {
    var jsonrpc = "2.0"
    var id: Int
    var method: String
    var params: P
}

private struct Notification: Encodable {
    var jsonrpc = "2.0"
    var method: String
}

/// The routing fields of an incoming message. Anything malformed decodes as nil.
private struct Header: Decodable {
    struct ErrorBody: Decodable {
        var code: Int
        var message: String?
    }

    var id: Int?
    var method: String?
    var error: ErrorBody?

    private enum CodingKeys: String, CodingKey { case id, method, error }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try? container.decodeIfPresent(Int.self, forKey: .id)
        method = try? container.decodeIfPresent(String.self, forKey: .method)
        error = try? container.decodeIfPresent(ErrorBody.self, forKey: .error)
    }
}

private struct Response<R: Decodable>: Decodable {
    var result: R
}

private struct InitializeParams: Encodable, Sendable {
    struct ClientInfo: Encodable, Sendable {
        var name: String
        var version: String
    }

    var clientInfo: ClientInfo
}

/// Accepts any result without inspecting it.
private struct IgnoredResult: Decodable, Sendable {
    init(from decoder: any Decoder) throws {}
}
