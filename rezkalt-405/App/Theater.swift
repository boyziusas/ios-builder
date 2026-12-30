import Foundation
import Observation

struct Ticket: Identifiable {
  let id = UUID()
  let key: PlayKey
  let episode: Episode?
  let source: Stream?
  var trailer = false
  var server: ViewingServer? = nil
  var voice: Int? = nil
  var quality: QualityVariant? = nil
  var direct = false
}

@MainActor
@Observable
final class Theater {
  var active: Playback?
  private var pending: Playback?
  private(set) var failure: (ticket: Ticket, reason: Problem)?

  func isRepairing(_ key: PlayKey) -> Bool {
    guard let job = pending, job.ticket.key.id == key.id else { return false }
    return job.repairTried
  }

  func progress(_ key:PlayKey) -> Double? {
    guard let job = pending, job.ticket.key.id == key.id else { return nil }
    return job.indexing
  }

  func preparing(_ key: PlayKey, trailer: Bool = false) -> Bool {
    guard let job = pending?.ticket else { return false }
    return job.key.id == key.id && job.trailer == trailer
  }

  func cancel(_ key: PlayKey) {
    if failure?.ticket.key.id == key.id { failure = nil }
    if let job = active, job.ticket.key.id == key.id { close(job); return }
    guard let job = pending, job.ticket.key.id == key.id else { return }
    pending = nil
    job.stop()
  }

  func open(_ ticket: Ticket, library: Library, force: Bool = false) {
    if preparing(ticket.key, trailer: ticket.trailer) {
      cancel(ticket.key)
      if !force { return }
    }
    guard active == nil || pending === active else { return }
    pending?.stop()
    failure = nil
    pending = nil
    let job = Playback(ticket: ticket)
    pending = job
    job.theater = self
    job.begin(library)
  }

  func show(_ job: Playback) {
    guard pending === job else { return }
    pending = nil
    active = job
  }

  func reject(_ job: Playback, reason: Problem) {
    guard pending === job || active === job else { return }
    job.closed = true
    failure = (job.ticket, reason)
    if pending === job { pending = nil }
    if active === job { active = nil }
    job.stop()
  }

  func close(_ job: Playback) {
    job.closed = true
    if pending === job { pending = nil }
    if active === job { active = nil }
    job.stop()
  }

  func cancelPending() {
    guard let job = pending, pending !== active else { return }
    pending = nil
    job.stop()
  }
}
