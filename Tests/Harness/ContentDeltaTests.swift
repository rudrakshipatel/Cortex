import Foundation

private func row(_ id: String, _ kind: String = "clinical", _ v: Int = 1) -> ContentRow {
    ContentRow(id: id, kind: kind, payload: try! JSONSerialization.data(withJSONObject: ["v": v]))
}

func runContentDeltaTests() {
    suite("ContentDelta: parse") {
        let json: [String: Any] = [
            "server_time": "2026-12-17T10:00:00Z",
            "ids": ["a", "b"],
            "changed": [["id": "b", "kind": "daily", "payload": ["v": 2]], ["kind": "x"]],
        ]
        let reply = ContentDelta.parse(try! JSONSerialization.data(withJSONObject: json))
        checkEqual(reply?.serverTime, "2026-12-17T10:00:00Z", "server time")
        checkEqual(reply?.ids, ["a", "b"], "ids")
        checkEqual(reply?.changed.count, 1, "malformed changed row skipped")
        checkEqual(reply?.changed.first?.kind, "daily", "kind")
        check(ContentDelta.parse(Data("[]".utf8)) == nil, "get_cases-shaped reply is not a delta")
        check(ContentDelta.parse(Data("{\"ids\":[]}".utf8)) == nil, "missing server_time")
    }

    suite("ContentDelta: merge") {
        let cached = [row("a", "clinical", 1), row("b", "clinical", 1), row("c", "daily", 1)]
        // b updated, c deleted, d added; server order d, a, b.
        let reply = ContentDeltaReply(serverTime: "t2", ids: ["d", "a", "b"],
                                      changed: [row("b", "clinical", 2), row("d", "daily", 1)])
        let m = ContentDelta.merge(cached: cached, reply: reply)
        checkEqual(m.rows.map(\.id), ["d", "a", "b"], "server order, deleted dropped")
        checkEqual(m.rows[2], row("b", "clinical", 2), "changed row wins")
        checkEqual(m.rows[1], row("a", "clinical", 1), "unchanged row kept from cache")
        checkEqual(m.missing, [], "nothing missing")
        // Nothing changed.
        let same = ContentDelta.merge(cached: cached, reply: ContentDeltaReply(serverTime: "t3", ids: ["a", "b", "c"], changed: []))
        check(ContentDelta.isUnchanged(cached: cached, merged: same.rows), "unchanged detected")
        // Server published an id the cache never had → missing → caller refetches.
        let gap = ContentDelta.merge(cached: cached, reply: ContentDeltaReply(serverTime: "t4", ids: ["a", "z"], changed: []))
        checkEqual(gap.missing, ["z"], "missing id reported")
        // Everything deleted → empty (authoritative).
        let none = ContentDelta.merge(cached: cached, reply: ContentDeltaReply(serverTime: "t5", ids: [], changed: []))
        check(none.rows.isEmpty && none.missing.isEmpty, "all deleted")
        // Duplicate ids don't duplicate rows.
        let dup = ContentDelta.merge(cached: cached, reply: ContentDeltaReply(serverTime: "t6", ids: ["a", "a"], changed: []))
        checkEqual(dup.rows.count, 1, "dedupe ids")
    }

    suite("ContentDelta: old-server fallback + cache") {
        check(ContentDelta.isMissingRPC(status: 404, body: ""), "404")
        check(ContentDelta.isMissingRPC(status: 400, body: "{\"code\":\"PGRST202\"}"), "PGRST202")
        check(!ContentDelta.isMissingRPC(status: 500, body: "x"), "500 is a failure, not missing")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("curion-harness-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("rows.json")
        checkEqual(ContentRowCache.load(from: url), .empty, "no file → empty cache")
        let cache = ContentRowCache(cursor: "t1", rows: [row("a"), row("b", "daily", 3)])
        try? cache.save(to: url)
        checkEqual(ContentRowCache.load(from: url), cache, "round trip")
        try? Data("garbage".utf8).write(to: url)
        checkEqual(ContentRowCache.load(from: url), .empty, "corrupt file → empty")
        try? FileManager.default.removeItem(at: dir)
    }

    suite("ClientVersion header") {
        checkEqual(ClientVersion.header(info: ["CFBundleShortVersionString": "1.2.4", "CFBundleVersion": "9"]),
                   "ios/1.2.4(9)", "ios header")
        checkEqual(ClientVersion.header(platform: "android", info: ["CFBundleShortVersionString": "1.2.4", "CFBundleVersion": "19"]),
                   "android/1.2.4(19)", "platform")
        checkEqual(ClientVersion.header(info: nil), "ios/0(0)", "missing info")
    }
}
