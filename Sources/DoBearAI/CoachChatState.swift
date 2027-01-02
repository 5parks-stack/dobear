import Foundation

/// The request bookkeeping behind the Coach chat, kept free of SwiftUI so its transitions can be tested.
///
/// A request is tied to the chat it was sent from by a `Ticket`. A reply only lands when its ticket still matches
/// the current chat and request, so a reply that arrives after "New chat" (or after a newer request) is dropped
/// instead of showing up in the wrong thread. A reply or failure that lands while the owner is on another screen
/// marks the chat unread until the Coach screen is viewed again.
public struct CoachChatState: Equatable, Sendable {
  public struct Ticket: Hashable, Sendable {
    public let chat: UUID
    public let request: UUID
    /// The owner's message this request answers, when it is a chat turn.
    public let message: UUID?
  }

  public enum Outcome: Equatable, Sendable { case replied, failed, cancelled }

  /// Changes on every "New chat"; tickets from an older chat are stale.
  public private(set) var chatID = UUID()
  /// The request currently waiting for a preview decision or a reply.
  public private(set) var inFlight: Ticket?
  /// The message awaiting a reply.
  public var pending: UUID? { inFlight?.message }
  /// Sent messages that got no reply (failed, cancelled or preview closed); each offers a retry.
  public private(set) var failed: Set<UUID> = []
  /// Something landed while the owner was away from the Coach screen.
  public private(set) var unread = false
  /// Whether the Coach screen is on screen right now.
  public private(set) var viewing = false

  public init() {}

  /// Starts a request. A message still waiting on an older request gets a retry instead of hanging.
  public mutating func begin(message: UUID? = nil) -> Ticket {
    if let old = inFlight?.message, old != message { failed.insert(old) }
    if let message { failed.remove(message) }
    let ticket = Ticket(chat: chatID, request: UUID(), message: message)
    inFlight = ticket
    return ticket
  }

  /// True while `ticket` is the live request of the current chat.
  public func isCurrent(_ ticket: Ticket) -> Bool { ticket.chat == chatID && inFlight == ticket }

  /// Settles a request. Returns true when its result belongs in the current chat; false means drop it.
  @discardableResult
  public mutating func settle(_ ticket: Ticket, _ outcome: Outcome) -> Bool {
    guard isCurrent(ticket) else { return false }
    inFlight = nil
    if outcome != .replied, let message = ticket.message { failed.insert(message) }
    // A user-initiated cancel happens on screen; anything else that lands away from Coach is news.
    if !viewing && outcome != .cancelled { unread = true }
    return true
  }

  /// A result delivered outside a ticket (for example a deterministic plan) still belongs to the current chat.
  public mutating func deliveredLocally() {
    if !viewing { unread = true }
  }

  /// The owner removed a message from the retry list by sending it again or deleting it.
  public mutating func forget(_ message: UUID) { failed.remove(message) }

  public mutating func setViewing(_ on: Bool) {
    viewing = on
    if on { unread = false }
  }

  /// "New chat": a fresh chat id makes every outstanding ticket stale.
  public mutating func reset() {
    chatID = UUID()
    inFlight = nil
    failed = []
    unread = false
  }
}
