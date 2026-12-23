// Memory seams: long-term recall (lessons) and per-thread conversation history with a resumable backend session.
import Foundation

/// A piece of scoped knowledge that memory can store and retrieve.
public struct MemoryItem: Sendable {
    /// Identifier understood by the backing memory.
    public var id: String
    /// Namespace used to limit recall.
    public var scope: String
    /// Application-defined category of knowledge.
    public var kind: String
    /// Content to remember or include in a prompt.
    public var text: String
    /// Ranking score assigned during recall.
    public var score: Double = 0
    /// Additional structured information retained with the item.
    public var metadata: JSON = [:]

    /// Creates an item with optional ranking and application metadata.
    public init(id: String, scope: String, kind: String, text: String, score: Double = 0, metadata: JSON = [:]) {
        self.id = id
        self.scope = scope
        self.kind = kind
        self.text = text
        self.score = score
        self.metadata = metadata
    }
}

/// Stores, recalls and removes long-lived knowledge across turns.
public protocol Memory: Sendable {
    /// Stores the item and returns its persistent identifier.
    @discardableResult func remember(_ item: MemoryItem) async throws -> String
    /// Best first, at most k items and maxChars of text in total.
    func recall(_ query: String, scope: String, k: Int, maxChars: Int) async throws -> [MemoryItem]
    /// Removes the item with the given identifier.
    func forget(_ id: String) async throws
}

/// Synchronous tier of `Memory`.
public protocol SyncMemory: Memory {
    /// Stores the item on the calling thread and returns its identifier.
    @discardableResult func remember(_ item: MemoryItem) throws -> String
    /// Best first, at most k items and maxChars of text in total.
    func recall(_ query: String, scope: String, k: Int, maxChars: Int) throws -> [MemoryItem]
    /// Removes the identified item on the calling thread.
    func forget(_ id: String) throws
}

/// One timestamped message in conversation history.
public struct ChatTurn: Sendable {
    /// Participant that produced this turn.
    public var role: String
    /// Message content saved in history.
    public var text: String
    /// Time of the turn in Unix seconds.
    public var at: Double
    /// Extra fields stored with the turn (for example the backend that answered).
    public var metadata: JSON = [:]

    /// Records a message, its time and any extra fields.
    public init(role: String, text: String, at: Double, metadata: JSON = [:]) {
        self.role = role
        self.text = text
        self.at = at
        self.metadata = metadata
    }
}

/// A thread's backend session: its id, the backend it belongs to and when it was last used.
public struct ChatSession: Sendable, Equatable {
    /// Identifier returned by the backend for resuming a session.
    public var id: String
    /// Backend that owns the session.
    public var backend: String
    /// Last use of the session in Unix seconds.
    public var at: Double

    /// Associates a backend session with its most recent activity.
    public init(id: String, backend: String, at: Double) {
        self.id = id
        self.backend = backend
        self.at = at
    }
}

/// Maintains conversation history and resumable sessions by thread.
public protocol ConversationMemory: Sendable {
    /// Reads stored turns in conversation order.
    func history(_ thread: String) async throws -> [ChatTurn]
    /// Keeps the newest `limit` turns, each with its metadata: an agent marks there where a conversation started over.
    func append(_ thread: String, _ turns: [ChatTurn]) async throws
    /// Replaces the history with the newest `limit` of `turns`; the session stays.
    func replace(_ thread: String, _ turns: [ChatTurn]) async throws
    /// The stored session, whether or not it is still within the TTL.
    func session(_ thread: String) async throws -> ChatSession?
    /// The backend session to resume, when it was used within the session TTL.
    func resumeId(_ thread: String, backend: String, now: Double) async throws -> String?
    /// Records or clears a thread's backend session at the supplied timestamp.
    func setSession(_ thread: String, id: String?, backend: String, at: Double) async throws
    /// Drops history and session; other keys stay.
    func clear(_ thread: String) async throws
}

/// Synchronous tier of `ConversationMemory`.
public protocol SyncConversationMemory: ConversationMemory {
    /// Reads stored turns in conversation order on the calling thread.
    func history(_ thread: String) throws -> [ChatTurn]
    /// Keeps the newest `limit` turns, each with its metadata: an agent marks there where a conversation started over.
    func append(_ thread: String, _ turns: [ChatTurn]) throws
    /// Replaces the history with the newest `limit` of `turns`; the session stays.
    func replace(_ thread: String, _ turns: [ChatTurn]) throws
    /// The stored session, whether or not it is still within the TTL.
    func session(_ thread: String) throws -> ChatSession?
    /// The backend session to resume, when it was used within the session TTL.
    func resumeId(_ thread: String, backend: String, now: Double) throws -> String?
    /// Records or clears the session on the calling thread.
    func setSession(_ thread: String, id: String?, backend: String, at: Double) throws
    /// Drops history and session; other keys stay.
    func clear(_ thread: String) throws
}
