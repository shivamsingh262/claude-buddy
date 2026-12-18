import Foundation
import Testing
@testable import ClaudeBuddy

struct HookServerRouteTests {
    func request(_ method: String, _ path: String, headers: [String: String] = [:], body: String = "") -> HookServer.Request {
        HookServer.Request(method: method, path: path, headers: headers, body: Data(body.utf8))
    }

    func route(_ method: String, _ path: String, headers: [String: String] = [:], body: String = "") -> HookServer.Route {
        HookServer.route(request(method, path, headers: headers, body: body))
    }

    func status(_ route: HookServer.Route) -> String? {
        guard case .reject(let status) = route else { return nil }
        return status
    }

    let json = ["content-type": "application/json"]
    let stop = #"{"hook_event_name":"Stop","session_id":"abc","cwd":"/tmp/p"}"#

    @Test func getEndpoints() {
        guard case .health = route("GET", "/health") else { Issue.record("expected health"); return }
        guard case .sessions = route("GET", "/sessions") else { Issue.record("expected sessions"); return }
        guard case .state = route("GET", "/state") else { Issue.record("expected state"); return }
        guard case .events = route("GET", "/events") else { Issue.record("expected events"); return }
    }

    /// Browsers always send Origin on cross-site requests (and EventSource sends it too).
    @Test(arguments: [("GET", "/health"), ("GET", "/sessions"), ("GET", "/state"), ("GET", "/events"), ("POST", "/event"),
                      ("POST", "/approve")])
    func originIsRefusedEverywhere(_ method: String, _ path: String) {
        var headers = json
        headers["origin"] = "https://example.com"
        #expect(status(route(method, path, headers: headers, body: stop)) == "403 Forbidden")
        headers["origin"] = "null"
        #expect(status(route(method, path, headers: headers, body: stop)) == "403 Forbidden")
    }

    @Test(arguments: [("POST", "/state"), ("POST", "/events"), ("GET", "/event"), ("PUT", "/event"), ("GET", "/"),
                      ("GET", "/state/"), ("GET", "/State"), ("GET", "/../state"), ("HEAD", "/health")])
    func unknownRoutes(_ method: String, _ path: String) {
        #expect(status(route(method, path, headers: json, body: stop)) == "404 Not Found")
    }

    @Test func eventIsDecodedWithItsTerminal() {
        var headers = json
        headers["x-tty"] = "/dev/ttys004"
        headers["x-term-program"] = "Apple_Terminal\" & quit"
        guard case .event(let event) = route("POST", "/event", headers: headers, body: stop) else {
            Issue.record("expected event"); return
        }
        #expect(event.hookEventName == "Stop")
        #expect(event.sessionId == "abc")
        #expect(event.cwd == "/tmp/p")
        #expect(event.terminal == TerminalInfo(tty: "/dev/ttys004"))
    }

    @Test func contentTypeWithParametersIsAccepted() {
        guard case .event = route("POST", "/event", headers: ["content-type": "Application/JSON; charset=utf-8"], body: stop) else {
            Issue.record("expected event"); return
        }
    }

    @Test(arguments: [nil, "text/plain", "application/x-www-form-urlencoded", "multipart/form-data"])
    func nonJSONContentTypeIsRefused(_ type: String?) {
        let headers = type.map { ["content-type": $0] } ?? [:]
        #expect(status(route("POST", "/event", headers: headers, body: stop)) == "415 Unsupported Media Type")
    }

    @Test(arguments: [
        "",
        "not json",
        "[]",
        #"{"session_id":"abc"}"#,
        #"{"hook_event_name":"Stop"}"#,
        #"{"hook_event_name":"","session_id":"abc"}"#,
        #"{"hook_event_name":"Stop","session_id":""}"#,
        #"{"hook_event_name":"Stop","session_id":42}"#,
        "{\"hook_event_name\":\"Stop\",\"session_id\":\"\(String(repeating: "a", count: 257))\"}",
    ])
    func badBodiesAreRefused(_ body: String) {
        #expect(status(route("POST", "/event", headers: json, body: body)) == "400 Bad Request")
    }

    @Test func longestSessionIdIsAccepted() {
        let body = "{\"hook_event_name\":\"Stop\",\"session_id\":\"\(String(repeating: "a", count: 256))\"}"
        guard case .event = route("POST", "/event", headers: json, body: body) else { Issue.record("expected event"); return }
    }

    /// A raw request goes through parse, then route.
    @Test func parsedStateRequestRoutes() {
        guard case .complete(let request) = HookServer.parse(Data("GET /state HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)) else {
            Issue.record("expected complete"); return
        }
        guard case .state = HookServer.route(request) else { Issue.record("expected state"); return }
    }

    // MARK: Server-Sent Events

    @Test func sseMessageIsOneDataLine() {
        let message = String(decoding: HookServer.sseMessage(Data(#"{"top":"idle"}"#.utf8)), as: UTF8.self)
        #expect(message == "data: {\"top\":\"idle\"}\n\n")
    }

    @Test func keepaliveIsAComment() {
        let comment = String(decoding: HookServer.keepaliveComment, as: UTF8.self)
        #expect(comment.hasPrefix(":"))
        #expect(comment.hasSuffix("\n\n"))
    }

    // MARK: POST /approve

    let approval = #"{"session_id":"abc","tool_name":"Bash","summary":"ls"}"#

    @Test func approveNeedsJSONAndAValidRequest() {
        guard case .approve(let request) = route("POST", "/approve", headers: json, body: approval) else {
            Issue.record("expected approve")
            return
        }
        #expect(request.sessionId == "abc" && request.toolName == "Bash" && request.summary == "ls")
        #expect(status(route("POST", "/approve", body: approval)) == "415 Unsupported Media Type")
        #expect(status(route("POST", "/approve", headers: ["content-type": "text/plain"], body: approval)) == "415 Unsupported Media Type")
        for bad in ["", "{}", "nope", #"{"session_id":"","tool_name":"Bash"}"#, #"{"session_id":"abc","tool_name":""}"#] {
            #expect(status(route("POST", "/approve", headers: json, body: bad)) == "400 Bad Request")
        }
        #expect(status(route("GET", "/approve")) == "404 Not Found")
    }
}

@MainActor
struct StateJSONTests {
    let store = SessionStore()
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func emptyStore() throws {
        let state = try object(store.stateJSON(buddy: nil))
        #expect(state["top"] as? String == "idle")
        #expect(state["error"] as? Bool == false)
        #expect(state["waiting"] as? Int == 0)
        #expect(state["subagents"] as? Int == 0)
        #expect(state["background"] as? Int == 0)
        #expect(state["project"] is NSNull)
        #expect(state["buddy"] is NSNull)
        #expect((state["sessions"] as? [Any])?.isEmpty == true)
    }

    @Test func countsAndTopSession() throws {
        store.apply(event("UserPromptSubmit", "a"), now: t0)
        store.apply(event("SubagentStart", "a", agent: "x1", agentType: "Explore"), now: t0)
        store.apply(event("SubagentStart", "a", agent: "x2"), now: t0)
        store.apply(event("UserPromptSubmit", "b"), now: t0)
        store.apply(event("SubagentStart", "b", agent: "bg"), now: t0)
        store.apply(event("Stop", "b"), now: t0.addingTimeInterval(1))
        let state = try object(store.stateJSON(buddy: "Mochi the dumpling"))
        #expect(state["top"] as? String == "finished")
        #expect(state["project"] as? String == "b")
        #expect(state["waiting"] as? Int == 1)
        #expect(state["subagents"] as? Int == 3)
        #expect(state["background"] as? Int == 1)
        #expect(state["buddy"] as? String == "Mochi the dumpling")
        let sessions = try #require(state["sessions"] as? [[String: Any]])
        #expect(sessions.map { $0["session_id"] as? String } == ["b", "a"])
        #expect(sessions[1]["state"] as? String == "working")
        #expect(sessions[1]["subagents"] as? Int == 2)
        #expect(sessions[1]["background"] as? Int == 0)
        #expect(sessions[0]["background"] as? Int == 1)
        #expect(sessions[1]["project"] as? String == "a")
        #expect(sessions[0]["changed_at"] as? String == "1970-01-12T13:46:41Z")
    }

    @Test func isOneLine() {
        store.apply(HookEvent(hookEventName: "UserPromptSubmit", sessionId: "s\n1", cwd: "/tmp/new\nline",
                              notificationType: nil, message: nil, toolName: nil, agentId: nil, agentType: nil), now: t0)
        #expect(!store.stateJSON(buddy: "a\nb").contains(UInt8(ascii: "\n")))
    }

    /// The server only pushes when the bytes change, so an event that changes nothing visible must
    /// give the same bytes.
    @Test func sameBytesUntilSomethingVisibleChanges() {
        store.apply(event("UserPromptSubmit"), now: t0)
        let before = store.stateJSON(buddy: "Mochi")
        store.apply(event("PostToolUse", tool: "Bash"), now: t0.addingTimeInterval(5))
        store.apply(event("SessionStart"), now: t0.addingTimeInterval(6))
        #expect(store.stateJSON(buddy: "Mochi") == before)
        store.apply(event("PermissionRequest", tool: "Bash"), now: t0.addingTimeInterval(7))
        #expect(store.stateJSON(buddy: "Mochi") != before)
    }
}
