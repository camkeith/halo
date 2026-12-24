import Foundation
import Testing

@testable import HaloPlatform

struct SystemSettingsPaneTests {
    private let end = "If Settings shows another page, close any open sheet."

    @Test func urls() {
        let security = "x-apple.systempreferences:com.apple.preference.security"
        #expect(SystemSettingsPane.root.absoluteString == security)
        #expect(SystemSettingsPane.microphone.url.absoluteString == "\(security)?Privacy_Microphone")
        #expect(SystemSettingsPane.typing.url.absoluteString == "\(security)?Privacy_Accessibility")
        #expect(SystemSettingsPane.inputMonitoring.url.absoluteString == "\(security)?Privacy_ListenEvent")
        #expect(
            SystemSettingsPane.keyboard.url.absoluteString
                == "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
        #expect(
            SystemSettingsPane.sound.url.absoluteString
                == "x-apple.systempreferences:com.apple.Sound-Settings.extension")
    }

    @Test func microphoneLines() {
        #expect(
            SystemSettingsPane.microphone.guideLines(regime: .accessibility, appName: "Halo") == [
                "Privacy & Security › Microphone", "Turn on Halo", end,
            ])
    }

    @Test func typingLinesBefore27Point3() {
        #expect(
            SystemSettingsPane.typing.guideLines(regime: .accessibility, appName: "Halo") == [
                "Privacy & Security › Accessibility", "Turn on Halo", "Confirm with Touch ID or your password", end,
            ])
        #expect(
            SystemSettingsPane.typing.guideLines(regime: .deviceControl, appName: "Halo") == [
                "Privacy & Security › Device Control and Data Access", "Turn on Halo",
                "Confirm with Touch ID or your password", end,
            ])
    }

    @Test func typingLinesOn27Point3() {
        #expect(
            SystemSettingsPane.typing.guideLines(regime: .protectionOverride, appName: "Halo") == [
                "Privacy & Security › System & App Protection Override", "Select Halo or click + to add it",
                "Use Choose Apps and select only the app you want. If unavailable, cancel and paste with ⌘V.", end,
            ])
    }

    @Test func inputMonitoringLines() {
        #expect(
            SystemSettingsPane.inputMonitoring.guideLines(regime: .protectionOverride, appName: "Halo") == [
                "Privacy & Security › Input Monitoring", "Turn on Halo, or click + and choose it", end,
            ])
    }

    @Test func keyboardLines() {
        #expect(
            SystemSettingsPane.keyboard.guideLines(regime: .accessibility, appName: "Halo") == [
                "Keyboard › Press 🌐 key to › Do Nothing",
                "Keyboard › Dictation › Shortcut: a choice other than the 🌐 key", end,
            ])
    }

    #if !HALO_APP_STORE
        @MainActor @Test func scopedTypingPromptsOnlyForTheChosenBundle() {
            var prompts: [[String: Any]] = []
            let result = PermissionRequests.requestScopedTyping(
                key: "target", all: "all.apps", ownID: "com.example.Halo",
                chooseApp: { "com.apple.TextEdit" }, prompt: { prompts.append($0) })
            #expect(result == .prompted)
            #expect(prompts.count == 1)
            #expect(prompts.first?["target"] as? String == "com.apple.TextEdit")
            #expect(prompts.first?["AXTrustedCheckOptionPrompt"] as? Bool == true)
            #expect(prompts.first?.count == 2)
        }

        @MainActor @Test(arguments: [nil, "", "*", "ALL.Apps", "com.example.Halo", "com.example.*", "a..b"])
        func invalidOrCancelledSelectionNeverPrompts(_ selected: String?) {
            let response = PermissionRequests.requestScopedTyping(
                key: "target", all: "all.apps", ownID: "com.example.halo", chooseApp: { selected },
                prompt: { _ in Issue.record("Unexpected typing request") })
            #expect(response == .cancelled)
        }

        @MainActor @Test func missingTargetOptionNeverOpensThePickerOrPrompts() {
            let result = PermissionRequests.requestScopedTyping(
                key: nil, all: "all",
                chooseApp: {
                    Issue.record("Unexpected picker")
                    return nil
                },
                prompt: { _ in Issue.record("Unexpected typing request") })
            #expect(result == .settings)
        }
    #endif

    @Test func meetingPaneURLs() {
        let security = "x-apple.systempreferences:com.apple.preference.security"
        #expect(SystemSettingsPane.systemAudio.url.absoluteString == "\(security)?Privacy_AudioCapture")
        #expect(SystemSettingsPane.calendars.url.absoluteString == "\(security)?Privacy_Calendars")
    }

    @Test func systemAudioLinesNameTheSystemAudioRecordingOnlySection() {
        #expect(
            SystemSettingsPane.systemAudio.guideLines(regime: .accessibility, appName: "Halo") == [
                "Privacy & Security › Screen & System Audio Recording",
                "Under System Audio Recording Only, turn on Halo", end,
            ])
    }

    @Test func calendarLines() {
        #expect(
            SystemSettingsPane.calendars.guideLines(regime: .protectionOverride, appName: "Halo") == [
                "Privacy & Security › Calendars", "Turn on Halo", end,
            ])
    }

    @Test func soundHasNoGuide() {
        #expect(SystemSettingsPane.sound.guideLines(regime: .accessibility, appName: "Halo").isEmpty)
    }

    @Test func everyGuideEndsWithTheSheetLine() {
        for pane in SystemSettingsPane.allCases where pane != .sound {
            for regime in PermissionRegime.allCases {
                #expect(pane.guideLines(regime: regime, appName: "Halo").last == end)
            }
        }
    }

    @Test func deviceControlNeverSaysAccessibility() {
        for pane in SystemSettingsPane.allCases {
            for line in pane.guideLines(regime: .deviceControl, appName: "Halo") {
                #expect(!line.contains("Accessibility"))
            }
        }
    }
}
