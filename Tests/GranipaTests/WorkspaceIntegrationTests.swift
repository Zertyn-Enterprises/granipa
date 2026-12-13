import Foundation
import GRDB
import Testing

@testable import Granipa

@MainActor
@Suite struct WorkspaceIntegrationTests {
    private typealias Object = [String: Any]
    private let port = UInt16.random(in: 50001...59000)
    private let token = UUID().uuidString

    private func send(_ method: String, _ path: String, _ body: Object? = nil, status: Int = 200,
                      headers: [String: String] = [:]) async throws -> Object {
        let url = try #require(URL(string: "http://127.0.0.1:\(port)" + path))
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await URLSession.shared.data(for: request)
        try #require((response as? HTTPURLResponse)?.statusCode == status, "\(method) \(path) expected \(status)")
        if data.isEmpty { return [:] }
        return try #require(try JSONSerialization.jsonObject(with: data) as? Object)
    }

    @Test func agentAndUserShareOneProjectAndRecoverEarlierText() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        var meeting = Meeting.new(title: "Kickoff", language: "es")
        meeting.startedAt = .now
        try db.save(meeting)
        try db.save(.new(meetingID: meeting.id, channel: .system, speaker: "Ana", text: "Plazo",
                         startSeconds: 30, endSeconds: 31, isFinal: true))
        let app = AppState(database: db)
        let server = APIServer()
        let api = WorkspaceAPI(app: app, access: .readWrite)
        try await server.start(port: port, token: UUID().uuidString, database: db, enhanceTrigger: { _ in },
                               workspace: api, workspaceToken: token)
        defer { Task { await server.stop() } }
        let version = "2026-07-28"
        let meta: Object = ["io.modelcontextprotocol/protocolVersion": version,
                            "io.modelcontextprotocol/clientInfo": ["name": "local", "version": "1"],
                            "io.modelcontextprotocol/clientCapabilities": Object()]
        let headers = ["MCP-Protocol-Version": version, "Mcp-Method": "server/discover"]
        let discover = try await send("POST", "/mcp", ["jsonrpc": "2.0", "id": 1, "method": "server/discover",
            "params": ["_meta": meta]], headers: headers)
        let discovery = try #require(discover["result"] as? Object)
        #expect((discovery["supportedVersions"] as? [String])?.contains(version) == true)

        let project = try await send("POST", "/v1/projects", ["name": "Studio"], status: 201)
        let pid = try #require(project["id"] as? String)
        let args: Object = ["title": "Plan", "markdown": "Draft", "projectID": pid, "tags": ["Plan", "#plan"],
                            "meetingIDs": [meeting.id], "pinned": true]
        let call: Object = ["jsonrpc": "2.0", "method": "tools/call", "id": 2,
                            "params": ["_meta": meta, "name": "create_note", "arguments": args] as Object]
        _ = try await send("POST", "/mcp", call, status: 400, headers: headers)
        #expect(app.notes.allSatisfy { $0.id == meeting.id })
        let rpc = try await send("POST", "/mcp", call, headers: [
            "MCP-Protocol-Version": version, "Mcp-Method": "tools/call", "Mcp-Name": "create_note"])
        let result = try #require(rpc["result"] as? Object)
        let created = try #require(result["structuredContent"] as? Object)
        let id = try #require(created["id"] as? String)
        let path = "/v1/notes/" + id
        let read = try await send("GET", path)
        let revision = try #require(read["revision"] as? String)
        #expect(app.note(id)?.info.tags == ["Plan"])
        #expect(app.note(id)?.meetingIDs == [meeting.id])
        let source = "/v1/workspace/meetings/" + meeting.id
        let detail = try await send("GET", source)
        #expect(detail["linkedNoteIDs"] as? [String] == [id])
        let page = try await send("GET", source + "/transcript?limit=1")
        #expect((page["items"] as? [Object])?.first?["startSeconds"] as? Double == 30)
        let patch: Object = ["revision": revision, "markdown": "Updated", "archived": true]
        app.pendingEdits.insert(id)
        _ = try await send("PATCH", path, patch, status: 409)
        app.pendingEdits.remove(id)
        let edited = try await send("PATCH", path, patch)
        _ = try await send("PATCH", path, patch, status: 409)
        let archived = try await send("GET", "/v1/notes?archived=true&projectID=" + pid)
        #expect(archived["total"] as? Int == 1)
        let history = try await send("GET", path + "/versions")
        let vid = try #require((history["items"] as? [Object])?.first?["id"] as? String)
        let newRevision = try #require(edited["revision"] as? String)
        _ = try await send("POST", path + "/restore", ["revision": newRevision, "versionID": vid])
        #expect(try db.fetchMeeting(id: id)?.notesMarkdown == "Draft")
        #expect(try db.noteVersions(id).rows.first?.markdown == "Updated")

        let task = try await send("POST", "/v1/tasks", ["sourceID": id, "text": "Send", "owner": "Ana",
                                                       "followUp": "2027-01-03"], status: 201)
        let tid = try #require(task["id"] as? String)
        #expect(task["projectID"] as? String == pid)
        let entry = try #require(app.taskCatalog.entries.first)
        app.editTask(entry) { $0.note = "confidential" }
        let waiting = try await send("GET", "/v1/tasks?scope=waiting&projectID=" + pid)
        #expect(waiting["total"] as? Int == 1)
        #expect(!String(describing: waiting).contains("confidential"))
        let hidden = try await send("GET", "/v1/tasks?query=confidential")
        #expect(hidden["total"] as? Int == 0)
        let taskRevision = try #require(task["revision"] as? String)
        let completed = try await send("PATCH", "/v1/tasks/" + tid, ["done": true, "revision": taskRevision])
        #expect(app.taskCatalog.openCount == 0)
        let completedRevision = try #require(completed["revision"] as? String)
        _ = try await send("PATCH", "/v1/tasks/" + tid, ["done": false, "revision": completedRevision])
        let reopened = AppState(database: db)
        #expect(reopened.taskCatalog.openCount == 1)
        #expect(reopened.taskCatalog.entries.first?.task.note == "confidential")
        #expect(reopened.note(id)?.meetingIDs.contains(meeting.id) == true)
        #expect(reopened.note(id)?.info.archived == true)
    }
}
