import Foundation
import Observation

// One screen owns the probes. A manual selection only consumes its own result.
// When a provider is blocked the user can explicitly choose a verified alternative.
@MainActor @Observable
final class WatchScan {
  typealias Request = @Sendable (Episode,Work,ViewingServer) async throws -> Stream
  private let request:Request
  @ObservationIgnored private var jobs = [ViewingServer:Task<Stream,Error>]()
  @ObservationIgnored private var generation = UUID()
  @ObservationIgnored private var route:String?
  @ObservationIgnored private var firstCheck = Date.distantPast
  private(set) var available = [ViewingServer]()
  private(set) var issues = [ViewingServer:Problem]()
  private(set) var active = false

  init(request:@escaping Request = { episode,work,server in
    try await Sources.shared.get(episode,work:work,server:server)
  }) {
    self.request = request
  }

  func cancel() {
    generation = UUID()
    for task in jobs.values { task.cancel() }
    jobs.removeAll()
    available.removeAll()
    issues.removeAll()
    route = nil
    active = false
  }

  func start(_ episode:Episode, work:Work, preferred:ViewingServer) {
    let identity = PlayKey(work:work,episode:episode.number).id
    if route == identity, Date().timeIntervalSince(firstCheck) < 44 { return }
    cancel()
    guard work.series ? episode.number > 0 : episode.number == 0 else { return }
    route = identity
    firstCheck = Date()
    active = true
    let token = generation
    var order = ViewingServer.native
    if let i = order.firstIndex(where:{ $0.label == work.source }) { let match = order.remove(at:i); order.insert(match,at:0) }
    if let i = order.firstIndex(of:preferred) { let match = order.remove(at:i); order.insert(match,at:0) }
    let published = PlaybackPolicy.published(episode,work:work,server:.auto,excluding:[])
      .filter { $0.serverLabel == ViewingServer.auto.label }
    if !published.isEmpty { order.insert(.auto,at:0) }
    let fetch = request
    for (offset,provider) in order.enumerated() {
      jobs[provider] = Task { [weak self] in
        do {
          if offset > 0 { try await Task.sleep(for:.milliseconds(offset * 125)) }
          try Task.checkCancellation()
          let result:Stream
          if provider == .auto {
            guard let file = await Resolver.first(published,work:work,excluding:[]) else { throw Problem.stream }
            result = file
          } else {
            result = try await Deadline.run(12) {
              try await fetch(episode,work,provider)
            }
            guard result.serverLabel == provider.label else { throw Problem.stream }
          }
          try Task.checkCancellation()
          if let self, self.generation == token { self.available.append(provider) }
          return result
        } catch {
          if let self, self.generation == token, !Task.isCancelled {
            self.issues[provider] = Problem.classify(error)
          }
          throw error
        }
      }
    }
  }

  func result(_ episode:Episode,work:Work,server:ViewingServer) async throws -> Stream {
    try Task.checkCancellation()
    start(episode,work:work,preferred:server)
    let stamp = generation
    let output:Stream
    if server == .auto {
      if let first = available.first, let job = jobs[first] {
        output = try await job.value
      } else {
        let pending = Array(jobs.values)
        output = try await Deadline.firstValid(pending) { task in try await task.value }
      }
    } else {
      guard let job = jobs[server] else { throw Problem.missing }
      output = try await job.value
    }
    try Task.checkCancellation()
    guard stamp == generation else { throw CancellationError() }
    return output
  }
}
