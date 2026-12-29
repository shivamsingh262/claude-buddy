import Testing
@testable import ClaudeBuddy

@MainActor
struct CallDescriptionTests {
    func describe(_ apps: [String], camera: Bool = false) -> String {
        MacConditions.describeCall(microphoneApps: apps, cameraOn: camera)
    }

    @Test func namesTheAppsUsingTheMicrophone() {
        #expect(describe(["zoom.us"]) == "zoom.us is using the microphone")
        #expect(describe(["Google Chrome", "Slack"]) == "Google Chrome and Slack are using the microphone")
        #expect(describe(["Arc", "Slack", "zoom.us"]) == "Arc, Slack and zoom.us are using the microphone")
    }

    @Test func mentionsTheCamera() {
        #expect(describe([], camera: true) == "A camera is on")
        #expect(describe(["FaceTime"], camera: true) == "FaceTime is using the microphone, and a camera is on")
        #expect(describe([]) == "The microphone was just in use")
    }

    @Test func siriAndDictationAreNotCalls() {
        for id in ["com.apple.CoreSpeech", "com.apple.assistantd", "com.apple.SiriNCService", "com.apple.speech.speechsynthesisd",
                   "com.apple.SpeechRecognitionCore.speechrecognitiond", "com.apple.VoiceControl"] {
            #expect(CallMonitor.isSystemSpeech(bundleID: id), "\(id)")
        }
        for id in ["us.zoom.xos", "com.google.Chrome.helper", "com.apple.FaceTime", "com.microsoft.teams2", "com.apple.WebKit.GPU", "com.apple.speechless"] {
            #expect(!CallMonitor.isSystemSpeech(bundleID: id), "\(id)")
        }
        #expect(!CallMonitor.isSystemSpeech(bundleID: nil))
    }
}
