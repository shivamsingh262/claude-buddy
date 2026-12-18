import Foundation
import Testing
@testable import ClaudeBuddy

struct HookRegistrationTests {
    let events = ["SessionStart", "UserPromptSubmit", "Stop"]

    func status(_ json: String?) -> HookRegistration.Status {
        HookRegistration.status(settings: json.map { Data($0.utf8) }, events: events)
    }

    /// A settings.json with one hook entry per event, each running `command`.
    func settings(_ events: [String], command: String = "/Users/me/.claude-buddy/claude-buddy-hook.sh") -> String {
        let entries = events.map { #""\#($0)": [{"hooks": [{"type": "command", "command": "\#(command)", "timeout": 5}]}]"# }
        return #"{"model": "opus", "hooks": {\#(entries.joined(separator: ", "))}}"#
    }

    @Test func readsEventsList() {
        #expect(HookRegistration.events(fromList: "SessionStart\n\n  Stop \nSessionEnd") == ["SessionStart", "Stop", "SessionEnd"])
        #expect(HookRegistration.events(fromList: "") == [])
    }

    @Test func noSettingsFileMissesEverything() {
        #expect(status(nil) == .missing(events))
        #expect(status("") == .missing(events))
        #expect(status("{}") == .missing(events))
        #expect(status(#"{"hooks": null}"#) == .missing(events))
    }

    @Test func allEventsRegistered() {
        #expect(status(settings(events)) == .complete)
    }

    @Test func reportsMissingEventsInListOrder() {
        #expect(status(settings(["Stop", "SessionStart"])) == .missing(["UserPromptSubmit"]))
    }

    @Test func otherHooksDontCount() {
        #expect(status(settings(events, command: "say done")) == .missing(events))
    }

    @Test func findsOurHookAmongOthers() {
        let json = #"""
        {"hooks": {
          "SessionStart": [{"hooks": [{"type": "command", "command": "say hi"}]},
                           {"hooks": [{"type": "command", "command": "~/.claude-buddy/claude-buddy-hook.sh"}]}],
          "UserPromptSubmit": [{"matcher": "", "hooks": [{"type": "command", "command": "a.sh"},
                                                         {"type": "command", "command": "/x/claude-buddy-hook.sh"}]}],
          "Stop": [{"hooks": [{"type": "command", "command": "/x/claude-buddy-hook.sh"}]}],
          "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "guard.sh"}]}]
        }}
        """#
        #expect(status(json) == .complete)
    }

    @Test func toleratesOddEntries() {
        // Wrong shapes inside an event are skipped rather than failing the whole check.
        let json = #"{"hooks": {"SessionStart": "nope", "UserPromptSubmit": [{"hooks": "nope"}, 3], "Stop": []}}"#
        #expect(status(json) == .missing(events))
    }

    @Test(arguments: ["not json", "[]", #"{"hooks": []}"#, #"{"hooks": "x"}"#])
    func unreadableSettings(_ json: String) {
        #expect(status(json) == .unreadable)
    }

    @Test func repositoryEventsListParses() throws {
        // The list bundled into the app is hooks/events.txt; it must read as plain event names.
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../hooks/events.txt")
        let names = HookRegistration.events(fromList: try String(contentsOf: file, encoding: .utf8))
        #expect(!names.isEmpty)
        #expect(names.allSatisfy { $0.range(of: "^[A-Za-z]+$", options: .regularExpression) != nil })
    }
}

struct ApprovalHookRegistrationTests {
    func registered(_ json: String?) -> Bool {
        HookRegistration.approvalHookRegistered(settings: json.map { Data($0.utf8) })
    }

    @Test func findsTheApprovalHookOnPermissionRequest() {
        let json = #"""
        {"hooks": {"PermissionRequest": [
          {"matcher": "Bash", "hooks": [{"type": "command", "command": "guard.sh"}]},
          {"hooks": [{"type": "command", "command": "~/.claude-buddy/claude-buddy-hook.sh", "timeout": 5}]},
          {"hooks": [{"type": "command", "command": "/Users/me/.claude-buddy/claude-buddy-approve.sh", "timeout": 150}]}
        ]}}
        """#
        #expect(registered(json))
    }

    @Test func theNormalHookAloneIsNotTheApprovalHook() {
        #expect(!registered(#"{"hooks": {"PermissionRequest": [{"hooks": [{"type": "command", "command": "claude-buddy-hook.sh"}]}]}}"#))
    }

    @Test func onlyPermissionRequestCounts() {
        #expect(!registered(#"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "claude-buddy-approve.sh"}]}]}}"#))
    }

    @Test(arguments: [nil, "", "not json", "[]", #"{"hooks": "x"}"#, #"{"hooks": {"PermissionRequest": "x"}}"#,
                      #"{"hooks": {"PermissionRequest": [{"hooks": "x"}, 3]}}"#])
    func oddSettingsAreNotRegistered(_ json: String?) {
        #expect(!registered(json))
    }
}
