import Foundation
import Observation

extension Notification.Name {
    /// Posted after all saved document state was cleared from disk.
    public static let chimSavedDocumentStateDidClear = Notification.Name("chim.savedDocumentStateDidClear")
    /// Posted after saved encoding overrides were cleared while other saved
    /// document state (positions, expansion) was kept.
    public static let chimEncodingOverridesDidClear = Notification.Name("chim.encodingOverridesDidClear")
}

/// Identifies one document revision.
///
/// `stableID` distinguishes files with identical names (a canonical file path
/// or a file resource identifier). `revision` changes whenever file content
/// changes, so records saved for an older revision never apply to a new one.
public struct DocumentIdentity: Hashable, Codable, Sendable {
    public var stableID: String
    public var revision: String

    public init(stableID: String, revision: String) {
        self.stableID = stableID
        self.revision = revision
    }

    /// Uses the resolved, standardized file path as the stable identity.
    public init(fileURL: URL, revision: String) {
        let canonical = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        self.init(stableID: canonical, revision: revision)
    }
}

/// Everything Chim remembers about one opened document.
public struct SavedDocumentState: Codable, Equatable, Sendable {
    /// Manual Document encoding override (stable encoding ID), if any.
    public var documentEncodingID: String?
    /// Manual Contents & Index encoding override (stable encoding ID), if any.
    public var navigationEncodingID: String?
    /// Archive target of the last shown topic, e.g. `/Introduction.html`.
    public var lastTopicTarget: String?
    /// Fragment (anchor) inside the last shown topic, without `#`.
    public var lastFragment: String?
    /// Vertical scroll offset of the last shown topic in points.
    public var lastScrollOffset: Double?
    /// IDs of expanded groups in the Contents tree, in display order.
    public var expandedNodeIDs: [String]

    public init(
        documentEncodingID: String? = nil,
        navigationEncodingID: String? = nil,
        lastTopicTarget: String? = nil,
        lastFragment: String? = nil,
        lastScrollOffset: Double? = nil,
        expandedNodeIDs: [String] = []
    ) {
        self.documentEncodingID = documentEncodingID
        self.navigationEncodingID = navigationEncodingID
        self.lastTopicTarget = lastTopicTarget
        self.lastFragment = lastFragment
        self.lastScrollOffset = lastScrollOffset
        self.expandedNodeIDs = expandedNodeIDs
    }

    /// True when there is nothing worth saving.
    public var isEmpty: Bool {
        documentEncodingID == nil
            && navigationEncodingID == nil
            && lastTopicTarget == nil
            && lastFragment == nil
            && lastScrollOffset == nil
            && expandedNodeIDs.isEmpty
    }
}

/// Local, per-document persistence keyed by ``DocumentIdentity`` (stable file
/// identity plus content revision). Records never leak across files or
/// revisions, and the store never reads interface language or system locale.
@MainActor
@Observable
public final class SavedDocumentStateStore {
    public static let storageKey = "chim.savedDocumentState.v1"
    public static let shared = SavedDocumentStateStore(defaults: .standard)

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String

    /// Stored records. Observable so `hasSavedState` stays live in views.
    private var records: [DocumentIdentity: SavedDocumentState]

    public init(defaults: UserDefaults = .standard, storageKey: String = SavedDocumentStateStore.storageKey) {
        self.defaults = defaults
        self.key = storageKey
        self.records = Self.load(from: defaults, key: storageKey)
    }

    /// True when at least one document record is stored.
    public var hasSavedState: Bool { !records.isEmpty }

    /// Number of stored document records.
    public var storedDocumentCount: Int { records.count }

    /// Stored state for exactly this identity (same stable ID and revision).
    public func state(for identity: DocumentIdentity) -> SavedDocumentState? {
        guard let state = records[identity], !state.isEmpty else { return nil }
        return state
    }

    public func hasSavedState(for identity: DocumentIdentity) -> Bool {
        state(for: identity) != nil
    }

    /// Stores `state` for `identity`. Records for other revisions of the same
    /// file are discarded because they are stale. Saving an empty state removes
    /// the record instead.
    public func save(_ state: SavedDocumentState, for identity: DocumentIdentity) {
        var next = records.filter { key, _ in
            key.stableID != identity.stableID || key.revision == identity.revision
        }
        if state.isEmpty {
            next[identity] = nil
        } else {
            next[identity] = state
        }
        setRecords(next)
    }

    /// Reads the current state (or an empty one) and writes back the mutation.
    public func update(_ identity: DocumentIdentity, _ transform: (inout SavedDocumentState) -> Void) {
        var state = records[identity] ?? SavedDocumentState()
        transform(&state)
        save(state, for: identity)
    }

    /// Replaces both manual encoding overrides for a document. `nil` clears one.
    public func setEncoding(documentID: String?, navigationID: String?, for identity: DocumentIdentity) {
        update(identity) { state in
            state.documentEncodingID = documentID
            state.navigationEncodingID = navigationID
        }
    }

    /// Drops the record for this exact identity (file replaced or removed).
    public func invalidate(_ identity: DocumentIdentity) {
        guard records[identity] != nil else { return }
        var next = records
        next[identity] = nil
        setRecords(next)
    }

    /// Drops records of this file saved under any other content revision.
    public func invalidateStaleRevisions(for identity: DocumentIdentity) {
        let next = records.filter { key, _ in
            key.stableID != identity.stableID || key.revision == identity.revision
        }
        guard next.count != records.count else { return }
        setRecords(next)
    }

    /// Clears both encoding overrides for every document. Positions and
    /// expanded nodes are kept.
    public func clearEncodingOverrides() {
        var next = records
        var changed = false
        for (identity, state) in records {
            guard state.documentEncodingID != nil || state.navigationEncodingID != nil else { continue }
            var updated = state
            updated.documentEncodingID = nil
            updated.navigationEncodingID = nil
            if updated.isEmpty {
                next[identity] = nil
            } else {
                next[identity] = updated
            }
            changed = true
        }
        guard changed else { return }
        setRecords(next)
        NotificationCenter.default.post(name: .chimEncodingOverridesDidClear, object: self)
    }

    /// Removes all saved document state. Source files and global preferences
    /// are untouched.
    public func clearAll() {
        guard !records.isEmpty else {
            if defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
            return
        }
        records = [:]
        defaults.removeObject(forKey: key)
        NotificationCenter.default.post(name: .chimSavedDocumentStateDidClear, object: self)
    }

    private func setRecords(_ next: [DocumentIdentity: SavedDocumentState]) {
        guard next != records else { return }
        records = next
        persist()
    }

    private func persist() {
        guard !records.isEmpty else {
            defaults.removeObject(forKey: key)
            return
        }
        let encoded = records
            .map { PersistedRecord(stableID: $0.key.stableID, revision: $0.key.revision, state: $0.value) }
            .sorted { ($0.stableID, $0.revision) < ($1.stableID, $1.revision) }
        guard let data = try? JSONEncoder().encode(encoded) else { return }
        defaults.set(data, forKey: key)
    }

    private static func load(from defaults: UserDefaults, key: String) -> [DocumentIdentity: SavedDocumentState] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([PersistedRecord].self, from: data) else {
            return [:]
        }
        var result: [DocumentIdentity: SavedDocumentState] = [:]
        for record in decoded where !record.state.isEmpty {
            result[DocumentIdentity(stableID: record.stableID, revision: record.revision)] = record.state
        }
        return result
    }

    private struct PersistedRecord: Codable {
        var stableID: String
        var revision: String
        var state: SavedDocumentState
    }
}
