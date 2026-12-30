import Foundation

@MainActor
final class Playback: Identifiable {
  let ticket: Ticket
  weak var theater: Theater?
  static var last: Playback?
  private(set) var stopped = false
  var closed = false
  var repairTried = false
  var indexing: Double?

  init(ticket: Ticket) { self.ticket = ticket }
  func begin(_ library: Library) { Self.last = self }
  func stop() { stopped = true }
}
