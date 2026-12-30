import Foundation

enum Deadline {
    static func run<T: Sendable>(_ seconds: Double, _ job: @escaping @Sendable () async throws -> T) async throws -> T {
        let (events, sink) = AsyncStream<Result<T, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let worker = Task {
            do { sink.yield(.success(try await job())) } catch { sink.yield(.failure(error)) }
        }
        let limit = Task {
            try await Task.sleep(for: .seconds(seconds))
            sink.yield(.failure(Problem.timeout))
        }
        defer {
            worker.cancel()
            limit.cancel()
            sink.finish()
        }
        for await event in events {
            try Task.checkCancellation()
            return try event.get()
        }
        throw CancellationError()
    }

    static func value<T: Sendable>(_ seconds: Double, _ job: @escaping @Sendable () async -> T) async -> T? {
        try? await run(seconds) { await job() }
    }
}

extension Deadline {
  static func firstValid<Input: Sendable, Output: Sendable>(
    _ choices: [Input], request: @escaping @Sendable (Input) async throws -> Output
  ) async throws -> Output {
    try Task.checkCancellation()
    guard !choices.isEmpty else { throw Problem.stream }
    let (events, continuation) = AsyncStream<Result<Output, Problem>>.makeStream()
    let workers = choices.map { choice in
      Task {
        do {
          try Task.checkCancellation()
          let result = try await request(choice)
          continuation.yield(.success(result))
        } catch {
          continuation.yield(.failure(Problem.classify(error)))
        }
      }
    }
    defer {
      continuation.finish()
      for worker in workers { worker.cancel() }
    }
    var remaining = workers.count
    var best: Problem?
    for await event in events {
      try Task.checkCancellation()
      switch event {
      case .success(let output): return output
      case .failure(let issue):
        // .missing is the weakest signal: report it only when every
        // candidate said missing; any other failure is more actionable.
        let rank: (Problem) -> Int = { problem in
          switch problem {
          case .verification: return 6
          case .blocked: return 5
          case .offline, .timeout, .unavailable: return 4
          case .page: return 3
          case .stream: return 2
          case .missing: return 0
          default: return 1
          }
        }
        if best == nil || rank(issue) > rank(best!) { best = issue }
        remaining -= 1
        if remaining == 0 { throw best ?? .stream }
      }
    }
    throw CancellationError()
  }
}

enum ServerChoice {
  static func resolve(_ requested: ViewingServer,
                      request: @escaping @Sendable (ViewingServer) async throws -> Stream) async throws -> Stream {
    try Task.checkCancellation()
    let stream = try await request(requested)
    try Task.checkCancellation()
    guard requested == .auto || stream.serverLabel == requested.label else { throw Problem.stream }
    return stream
  }
}
