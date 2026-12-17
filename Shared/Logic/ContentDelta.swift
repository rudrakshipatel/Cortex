import Foundation

// Pure incremental content sync (contract §4: `get_cases_delta`).
// Foundation only — exercised by the standalone harness in Tests/Harness.

/// One published content row as the server sends it. `payload` holds the raw
/// JSON bytes of the row's payload object (decoded into models by the app).
struct ContentRow: Codable, Equatable {
    let id: String
    let kind: String
    let payload: Data
}

/// A parsed `get_cases_delta` reply.
struct ContentDeltaReply: Equatable {
    let serverTime: String
    /// Every currently published non-MCQ id (anything else is deleted).
    let ids: [String]
    /// Rows created/updated after `p_since` (all rows when `p_since` was null).
    let changed: [ContentRow]
}

/// The on-disk cache that makes the delta possible: the raw rows plus the
/// cursor they're current to. Kept in one file so the cursor can never be
/// ahead of the rows it describes.
struct ContentRowCache: Codable, Equatable {
    var cursor: String?
    var rows: [ContentRow]

    static let empty = ContentRowCache(cursor: nil, rows: [])

    static func load(from url: URL) -> ContentRowCache {
        guard let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(ContentRowCache.self, from: data) else { return .empty }
        return c
    }

    func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

enum ContentDelta {
    /// Parse the RPC reply; nil when it isn't the expected shape.
    static func parse(_ data: Data) -> ContentDeltaReply? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let time = obj["server_time"] as? String, !time.isEmpty,
              let ids = obj["ids"] as? [Any] else { return nil }
        let changedRaw = obj["changed"] as? [[String: Any]] ?? []
        var changed: [ContentRow] = []
        for r in changedRaw {
            guard let id = r["id"] as? String, let kind = r["kind"] as? String,
                  let payload = r["payload"],
                  // fragmentsAllowed: keep even an odd payload as a row (it just
                  // won't decode into a case), so it never reads as "missing".
                  let pdata = try? JSONSerialization.data(withJSONObject: payload, options: .fragmentsAllowed)
            else { continue }
            changed.append(ContentRow(id: id, kind: kind, payload: pdata))
        }
        return ContentDeltaReply(serverTime: time,
                                 ids: ids.compactMap { $0 as? String },
                                 changed: changed)
    }

    /// Apply a delta to the cached rows. The result is ordered like `ids`
    /// (the server's order), takes each changed row over its cached copy, and
    /// drops every id the server no longer publishes. `missing` lists ids the
    /// server publishes that neither the cache nor the delta can supply — the
    /// caller must then refetch everything (p_since = null).
    static func merge(cached: [ContentRow], reply: ContentDeltaReply) -> (rows: [ContentRow], missing: [String]) {
        var byId: [String: ContentRow] = [:]
        for r in cached { byId[r.id] = r }
        for r in reply.changed { byId[r.id] = r }
        var rows: [ContentRow] = [], missing: [String] = [], seen = Set<String>()
        for id in reply.ids where seen.insert(id).inserted {
            if let r = byId[id] { rows.append(r) } else { missing.append(id) }
        }
        return (rows, missing)
    }

    /// True when the result is the same content the cache already holds
    /// (nothing to re-apply).
    static func isUnchanged(cached: [ContentRow], merged: [ContentRow]) -> Bool {
        cached == merged
    }

    /// The RPC isn't deployed (old server): 404, or PostgREST's "function not
    /// found" (PGRST202).
    static func isMissingRPC(status: Int, body: String) -> Bool {
        status == 404 || body.contains("PGRST202")
    }
}

/// `X-Client-Version` header value (contract §5), e.g. "ios/1.2.4(9)".
enum ClientVersion {
    static func header(platform: String = "ios", info: [String: Any]?) -> String {
        let short = (info?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "0"
        let build = (info?["CFBundleVersion"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "0"
        return "\(platform)/\(short)(\(build))"
    }
}
