import Foundation

/// Stateless Streamable HTTP. No persistent sessions or server-initiated events.
extension WorkspaceAPI {
    func mcp(_ request: HTTPRequest) async -> HTTPResponse {
        guard request.method == "POST" else { return HTTPResponse(status: 405, body: Data(), allow: "POST") }
        guard request.hasJSONContent else { return .error(415, "Expected application/json.") }
        guard let rpc = request.jsonObject else {
            return .object(400, ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        let versions = ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26"]
        let version = request.headers["mcp-protocol-version"] ?? "2025-03-26"
        let modern = version == versions.first
        let id = rpc["id"]
        func failure(_ code: Int, _ message: String, _ status: Int = 200, data: [String: Any]? = nil) -> HTTPResponse {
            var error: [String: Any] = ["code": code, "message": message]
            error["data"] = data
            return .object(status, ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": error])
        }
        func success(_ result: [String: Any]) -> HTTPResponse {
            var payload = result
            if modern { payload["resultType"] = "complete" }
            return .object(200, ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": payload])
        }
        guard rpc["jsonrpc"] as? String == "2.0", let method = rpc["method"] as? String,
              rpc["params"] == nil || rpc["params"] is [String: Any] else {
            return failure(-32600, "Invalid Request", 400)
        }
        if let id, !(id is String) {
            guard let number = id as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number is Int else {
                return .object(400, ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid ID"]])
            }
        }
        guard versions.contains(version) else {
            return failure(-32022, "Unsupported protocol version", 400, data: ["supported": versions, "requested": version])
        }
        let params = rpc["params"] as? [String: Any] ?? [:]
        let meta = params["_meta"] as? [String: Any]
        let bodyVersion = meta?["io.modelcontextprotocol/protocolVersion"] as? String
        if modern || bodyVersion != nil {
            guard bodyVersion == version, request.headers["mcp-protocol-version"] == version,
                  request.headers["mcp-method"] == method,
                  method != "tools/call" || (request.headers["mcp-name"] != nil && request.headers["mcp-name"] == params["name"] as? String)
            else { return failure(-32020, "Missing or inconsistent MCP headers.", 400) }
            guard let client = meta?["io.modelcontextprotocol/clientInfo"] as? [String: Any],
                  client["name"] is String, client["version"] is String,
                  meta?["io.modelcontextprotocol/clientCapabilities"] is [String: Any] else {
                return failure(-32602, "Missing client metadata.", 400)
            }
        }
        guard id != nil else {
            // Notifications never run tools, even if malformed clients omit the request ID.
            return HTTPResponse(status: method.hasPrefix("notifications/") ? 202 : 400, body: Data())
        }
        let info = ["name": "granipa", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"]
        let capabilities = ["tools": ["listChanged": false]]
        switch method {
        case "initialize" where !modern:
            let requested = params["protocolVersion"] as? String ?? ""
            let negotiated = versions.dropFirst().contains(requested) ? requested : "2025-11-25"
            return success(["protocolVersion": negotiated, "capabilities": capabilities, "serverInfo": info])
        case "server/discover":
            return success(["supportedVersions": versions, "capabilities": capabilities, "serverInfo": info])
        case "ping":
            return success([:])
        case "tools/list":
            let list = tools.map { tool -> [String: Any] in
                ["name": tool.name, "description": tool.summary, "inputSchema": tool.schema,
                 "annotations": ["readOnlyHint": !tool.writes, "openWorldHint": tool.name == "enhance_meeting"]]
            }
            return success(["tools": list])
        case "tools/call":
            guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }),
                  params["arguments"] == nil || params["arguments"] is [String: Any] else {
                return failure(-32602, "Unknown or unavailable tool, or invalid arguments.")
            }
            let response = await call(tool, fields: params["arguments"] as? [String: Any] ?? [:])
            let text = String(decoding: response.body, as: UTF8.self)
            var result: [String: Any] = ["content": [["type": "text", "text": text]], "isError": response.status >= 400]
            if response.status < 400, version != "2025-03-26" {
                result["structuredContent"] = try? JSONSerialization.jsonObject(with: response.body)
            }
            return success(result)
        default:
            return failure(-32601, "Method not found", modern ? 404 : 200)
        }
    }
}
