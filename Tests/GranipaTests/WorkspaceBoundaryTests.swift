import Foundation
import GRDB
import Testing

@testable import Granipa

@MainActor
@Suite struct WorkspaceBoundaryTests {
    private let token = UUID().uuidString
    private let note = #"{"title":"Plan","markdown":"Checklist"}"#

    private func request(
        _ path: String, db: AppDatabase, workspace: WorkspaceAPI?,
        bearer: String?, body: String? = nil, origin: String? = nil, workspaceToken: String? = nil
    ) async -> HTTPResponse {
        var headers = [
            "host": "localhost",
            "content-type": "application/json",
            "accept": "application/json, text/event-stream",
            "mcp-protocol-version": "2025-11-25",
        ]
        if let bearer { headers["authorization"] = "Bearer \(bearer)" }
        headers["origin"] = origin
        let request = HTTPRequest(
            method: body == nil ? "GET" : "POST", path: path, query: [:],
            headers: headers, body: Data((body ?? "").utf8))
        return await APIRouter.handle(
            request, token: token, database: db, enhanceTrigger: { _ in },
            workspace: workspace, workspaceToken: workspaceToken)
    }

    private func json(_ response: HTTPResponse) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
    }

    private func noteIDs(db: AppDatabase, workspace: WorkspaceAPI) async throws -> [String] {
        let response = await request("/v1/notes", db: db, workspace: workspace, bearer: token)
        try #require(response.status == 200)
        let items = try #require(try json(response)["items"] as? [[String: Any]])
        return try items.map { item in try #require(item["id"] as? String) }
    }

    private func seedLegacyMeeting(path: String) throws -> Meeting {
        let queue = try DatabaseQueue(path: path)
        try AppDatabase.migrator.migrate(queue, upTo: "v14-personal-tasks")
        var meeting = Meeting.new(title: "Planificación", language: "es-ES")
        meeting.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        meeting.notesMarkdown = "## Agenda\n\n- Revisar presupuesto"
        meeting.actionItemsJSON = #"[{"text":"Enviar informe","owner":"Ana","done":false}]"#
        try queue.write { db in try meeting.insert(db) }
        try queue.close()
        return meeting
    }

    @Test func legacyNotesRemainAccessibleOncePerMeetingAfterReopening() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("library.sqlite").path
        let meeting = try seedLegacyMeeting(path: path)
        for _ in 0..<2 {
            let queue = try DatabaseQueue(path: path)
            let db = try AppDatabase(writer: queue)
            let app = AppState(database: db)
            defer { withExtendedLifetime(app) {} }
            let workspace = WorkspaceAPI(app: app, access: .readOnly)
            #expect(try db.fetchMeetings() == [meeting])
            let ids = try await noteIDs(db: db, workspace: workspace)
            #expect(ids == [meeting.id])
            let response = await request(
                "/v1/notes/\(meeting.id)", db: db, workspace: workspace, bearer: token)
            try #require(response.status == 200)
            let detail = try json(response)
            #expect(detail["id"] as? String == meeting.id)
            #expect(detail["title"] as? String == meeting.title)
            #expect(detail["markdown"] as? String == meeting.notesMarkdown)
            let revision = try #require(detail["revision"])
            #expect(!(revision is NSNull))
            try queue.close()
        }
    }

    @Test func bothTransportsRequireAuthenticationAndAnEnabledWorkspace() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let app = AppState(database: db)
        defer { withExtendedLifetime(app) {} }
        let workspace = WorkspaceAPI(app: app, access: .readWrite)
        let dedicated = UUID().uuidString
        let list = #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#
        for path in ["/v1/notes", "/mcp"] {
            let body = path == "/mcp" ? list : nil
            for bearer: String? in [nil, UUID().uuidString] {
                let denied = await request(
                    path, db: db, workspace: workspace, bearer: bearer, body: body)
                #expect(denied.status == 401)
            }
            let disabled = await request(
                path, db: db, workspace: nil, bearer: token, body: body)
            #expect(disabled.status == 404)
            let legacy = await request(
                path, db: db, workspace: workspace, bearer: token, body: body,
                workspaceToken: dedicated)
            #expect(legacy.status == 401)
            let authorized = await request(
                path, db: db, workspace: workspace, bearer: dedicated, body: body,
                workspaceToken: dedicated)
            #expect(authorized.status == 200)
        }
        let foreign = await request(
            "/mcp", db: db, workspace: workspace, bearer: token, body: list,
            origin: "https://external.invalid")
        #expect(foreign.status == 403)
    }

    @Test func readOnlyBlocksNoteCreationThroughRESTAndMCP() async throws {
        let db = try AppDatabase(writer: DatabaseQueue())
        let app = AppState(database: db)
        defer { withExtendedLifetime(app) {} }
        let reader = WorkspaceAPI(app: app, access: .readOnly)
        let rest = await request(
            "/v1/notes", db: db, workspace: reader, bearer: token, body: note)
        #expect(rest.status == 403)
        let create = """
            {"jsonrpc":"2.0","id":2,"method":"tools/call",
             "params":{"name":"create_note","arguments":\(note)}}
            """
        let denied = await request("/mcp", db: db, workspace: reader, bearer: token, body: create)
        let rpc = try json(denied)
        let error = rpc["error"] as? [String: Any]
        let result = rpc["result"] as? [String: Any]
        #expect(error != nil || result?["isError"] as? Bool == true)
        let ids = try await noteIDs(db: db, workspace: reader)
        #expect(ids.isEmpty)
        #expect(try db.fetchMeetings().isEmpty)

        // The same arguments must succeed when the caller can write.
        let writer = WorkspaceAPI(app: app, access: .readWrite)
        let allowed = await request("/mcp", db: db, workspace: writer, bearer: token, body: create)
        #expect(allowed.status == 200)
        let created = try await noteIDs(db: db, workspace: reader)
        #expect(created.count == 1)
    }
}
