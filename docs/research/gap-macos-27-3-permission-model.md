# Gap: the macOS 27.0 to 27.3 permission model for hotkeys, text insertion and context (Halo)

- **Date:** 2026-11-30 (macOS 27.3 beta 3 was released today)
- **Scope:** A non-sandboxed, Developer ID, Hardened Runtime dictation app (Halo). The question is which TCC grant each core operation needs on macOS 26.x, on 27.0 to 27.2.1 ("Device Control and Data Access") and on the 27.3 betas ("System & App Protection Override" plus a new "Accessibility"), how to detect and request those grants, which settings deep links still work, what the new transparency indicator does, what the assistive-technology entitlement is, where pasteboard privacy stands, and when 27.3 ships.
- **Method:** Apple primary sources (developer news, the 27.2 and 27.3 beta 2 and beta 3 release notes, a support article, AppKit, CoreGraphics and Device Management doc JSON, Quinn's DTS forum answers). Hands-on reports and code from open-source apps that adapted in the last two weeks (VoiceInk, Cindy, Hex, Handy, BetterDisplay, LinguaX, VoiceiQ). Binary string diffs of the 27.3 betas (ipsw-diffs) as low-confidence corroboration. A compile-and-run check of the detection code on this Mac.
- **Limits:** The dev machine runs macOS 26.1 (25B78), so no 27.x behavior was tested here. Every 27.3 claim comes from beta 2 (26C5047e, 2026-11-16) unless it says beta 3 (26C5056a, 2026-11-30). Beta behavior can change before release.
- **Confidence:** **[H]** Apple primary source or several independent hands-on reports. **[M]** One credible hands-on report, or a consistent inference from several sources. **[L]** Binary strings, a single unverified claim, or reasoning only.
- **Licenses of code studied:** VoiceInk is GPL-3.0 (study only, do not copy). Cindy is Apache-2.0 (can be adapted with attribution and a NOTICE entry). Hex, Handy and VoiceiQ are MIT or Apache-2.0.

---

## TL;DR

1. **There are three permission regimes, not two.** macOS 26.x calls the setting "Accessibility". macOS 27.0 through 27.2.1 only renamed the same list to **"Device Control and Data Access"**: same TCC service, same APIs, the prompt still appears, and the `Privacy_Accessibility` anchor still opens the list **[H]**. macOS **27.3** (beta 2, 2026-11-16) splits it into **System & App Protection Override** (SAPO: any app that controls other apps, including by posting keyboard events) and a new **Accessibility** list that holds only apps "with an Accessibility designation, such as screen readers and voice control tools" and has no **+** button **[H]**. Report 07's onboarding (section 3) is still correct for 26.x and, with the new label, for 27.0 to 27.2. It is wrong for 27.3.
2. **On 27.3 Halo cannot make macOS prompt for SAPO.** `AXIsProcessTrustedWithOptions(prompt: true)` shows nothing and does not add the app to the list. That holds with or without the new target key (FB25788262). Dragging the app into the list is refused. The user has to click **+**, pick Halo, choose a scope, confirm a full-page warning and enter a password **[H for beta 2]**. Beta 3 binaries add a "Recently Requested" entry to the **+** menu, so making a request may soon put Halo one click away **[L]**.
3. **"Choose Apps" passes `AXIsProcessTrusted()` but blocks the system-wide paths that dictation apps use.** Under a Choose Apps grant, `CGEventPost` to the HID or session tap (synthetic Cmd+V, typed text) is **dropped silently**, even when the target is a chosen app and is frontmost. `CGPreflightPostEventAccess()` is false and active (`.defaultTap`) taps get no events. AX calls to apps that are not chosen fail at once with `kAXErrorAPIDisabled` (-25211). The system-wide `AXFocusedApplication` query fails with -25204. Two paths still work for **chosen** apps: events posted to the app's pid with `CGEventPostToPid`, and AX calls on that app's own element. An "Ask First" target pops "Allow ... to temporarily control ...?" once (with "Allow Until Tomorrow") **[M]** (Cindy hands-on 2026-11-24, VoiceInk #1089, Apple DTS forum 860768, LinguaX).
4. **Detecting the scope is solved, and the check is live.** `AXIsProcessTrustedWithOptions` with `kAXTrustedCheckOptionTargetBundleIdentifier` set to `kAXTrustedCheckTargetAllApplications` (`"*"`) is true only for the full grant. Set to a bundle ID, it is accurate for that target. It reflects changes without a relaunch **[M/H]**. Both constants are in the Xcode 27.3 SDK (introduced 27.3) but not the 27.2 SDK **[H]**. Look them up at run time with `dlsym`. That code was compiled here under Swift 6.2 strict concurrency and correctly returns nil on 26.1. Do not use `CGPreflightPostEventAccess()` as a live check, because it keeps its launch-time answer **[M]**.
5. **Hotkeys: a listen-only tap with Input Monitoring keeps modifier-only hotkeys working on 27.3, whatever the SAPO scope** **[M]**. An active `.defaultTap` needs PostEvent, which now sits under the **full** SAPO grant. Choose Apps does not allow it **[M/H]**. This settles the 02-versus-07 conflict in favor of 07's listen-only design. `CGRequestListenEventAccess()` showed no alert on 27.3 beta 2 in one test (an unsigned app) **[M]**.
6. **The transparency indicator (a blue "stack behind a cursor" live activity in the menu bar or Dynamic Island) should be expected on every synthetic paste and on AX use, and it may stay up continuously.** Apple's beta 2 and beta 3 notes say apps that post CoreGraphics input events display a live activity, and that apps using the Accessibility API or listening event taps do too. The beta 2 bug that hid it for posted events is fixed in beta 3 **[H for the wording]**. Gruber and BetterDisplay describe it as persistent for always-running utilities. BetterDisplay warns that an Input Monitoring method "may still show" it **[M/L]**. The hidden `defaults` switch that 9to5Mac published for beta 2 is probably dead in beta 3 **[L]**.
7. **The assistive-technology entitlement is not available yet.** Apple promised entitlements for disk backup and for "the new Accessibility settings to provide assistive technologies", with "details ... soon". Nothing has been published as of 2026-11-30 **[H]**. System Settings in beta 2 contains the string `com.apple.developer.assistive-technology` next to "Found %ld real accessibility apps with the entitlement" **[L/M]**. Apple's own example of an eligible app type includes "voice control tools", but it is unknown whether a productivity dictation app qualifies. Plan without it and apply when the process opens.
8. **Pasteboard privacy is still unresolved.** macOS 27.2 removed the `EnablePasteboardPrivacyDeveloperPreview` default **[H]**. No public test shows the alert is enforced by default on 27.2 or 27.3. A hands-on spike found it was **not** enforced on 27.0.1 **[L/M]**. Nothing documents or tests whether a target app's read after a *synthetic* Cmd+V counts as "user originated and paste related". If it does not, the alert would name the **target** app (for example "Slack is trying to access the pasteboard"), not Halo **[unknown]**.
9. **Timing:** 27.3 beta 1 shipped 2026-11-03, beta 2 on 2026-11-16 and beta 3 on 2026-11-30. 9to5Mac (as relayed by a secondary outlet) expects release in December 2026. My estimate is mid-December 2026 to late January 2027 **[M/L]**. Either way it ships before Halo v1. Two things hint that the design is settling. Beta 3 removed the per-app-permission and indicator feature flags from HIServices, SkyLight and the TCC feature-flag domain, which suggests the behavior is now always on. And Apple has not published the entitlement details or the PostEvent fix (FB25626409) yet **[L]**.
10. **What this means for Halo:** Ship three onboarding flows chosen by OS version. Make insertion depend on the grant scope (full: HID paste plus allowlisted AX; Choose Apps: per-target check, then `CGEventPostToPid` or AX; none: clipboard plus HUD). Use listen-only hotkeys with Input Monitoring. Keep one TCC identity (Halo.app) for the tap, AX and event posting. Design copy that explains the indicator. Build a 27.3 test matrix now, on a beta 3 machine or VM.

---

## 1. Timeline (all dates verified)

| Date | Event | Source | Conf. |
|---|---|---|---|
| 2025-05-12 | Pasteboard privacy developer preview (`EnablePasteboardPrivacyDeveloperPreview`, macOS 15.4+) announced | [Tsai](https://mjtsai.com/blog/2025/05/12/pasteboard-privacy-preview-in-macos-15-4/) | H |
| 2026-09-14 | macOS 27.0 (26A428) ships. The Accessibility list is now labeled "Device Control and Data Access" (SecurityPrivacyExtension `ACCESSIBILITY` string). "Apps can no longer access the local TCC database directly." | [Apple releases RSS](https://developer.apple.com/news/releases/rss/releases.rss); [Sorla #74](https://github.com/markstrom/sorla/issues/74) (2026-09-25, 26A428); [macOS 27 RN](https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes) | H |
| 2026-09-28 | macOS 27.0.1 (26A434) | RSS | H |
| 2026-10-02 | Apple: "Updates to Full Disk Access in macOS" (additional controls coming; AI agents cited) | [Apple news p6zjojqw](https://developer.apple.com/news/?id=p6zjojqw) | H |
| 2026-10-26 | macOS 27.2 (26B123). Release notes: "The `EnablePasteboardPrivacyDeveloperPreview` user default has been removed. (186955507)" | [macOS 27.2 RN](https://developer.apple.com/documentation/macos-release-notes/macos-27_2-release-notes) | H |
| 2026-11-03 | macOS 27.3 beta 1 (26C5035r); Xcode 27.3 beta 1 (27C5020n). No permission split yet. | RSS; ipsw-diffs b1 to b2 diff adds the feature flags | H |
| 2026-11-09 | macOS 27.2.1 (26B131). The "Device Control and Data Access" label is confirmed on 27.2.1 | RSS; [StableBar PR #738](https://github.com/Seb-GRAF/StableBar/pull/738) | H |
| 2026-11-16 | macOS 27.3 beta 2 (26C5047e) and Xcode 27.3 beta 2 (27C5035i). Apple announces the SAPO/Accessibility split, Choose Apps, Ask First, the indicator and future entitlements. Support article 149699 published. | [Apple news oqng0zjk](https://developer.apple.com/news/?id=oqng0zjk); [support 149699](https://support.apple.com/en-us/149699); [27.3 b2 RN (archived 2026-11-19)](http://web.archive.org/web/20261119203158/https://developer.apple.com/tutorials/data/documentation/macos-release-notes/macos-27_3-release-notes.json) | H |
| 2026-11-17 | pyobjc metadata for the Xcode 27.3 b2 SDK adds `kAXTrustedCheckOptionTargetBundleIdentifier` and `kAXTrustedCheckTargetAllApplications`, both `introduced: 27.3` | [pyobjc a14f2bd](https://github.com/ronaldoussoren/pyobjc/commit/a14f2bd) | H |
| ~2026-11-23 | Quinn (DTS): PostEvent now falls under SAPO; 27.3b2 has a PostEvent bug; the `Privacy_Accessibility` URL "has never been documented" | [forum 857997](https://developer.apple.com/forums/thread/857997), [858535](https://developer.apple.com/forums/thread/858535), [858112](https://developer.apple.com/forums/thread/858112) | H (Apple staff) |
| 2026-11-23/24 | VoiceInk #1089, Hex #2751 and Cindy's hands-on matrix report the Choose Apps failures | see section 11 | M |
| 2026-11-28 | VoiceInk ships `ControlPermission.swift` (commits 0586526, 7c3f8b3) | [VoiceInk](https://github.com/Beingpax/VoiceInk/commits/main/VoiceInk/Infrastructure/SystemIntegration/Accessibility/ControlPermission.swift) | H (code) |
| 2026-11-30 | macOS 27.3 beta 3 (26C5056a). Release notes move "WebKit interaction" (192510863) and "CG-posted events may not display a live activity" (192728601) from Known Issues to **Fixed** | [27.3 b3 RN](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes) | H |

---

## 2. What Apple actually said (primary text)

Apple developer news, 2026-11-16 ([oqng0zjk](https://developer.apple.com/news/?id=oqng0zjk)). The same text appears in the 27.3 beta 2 and beta 3 release notes (192585326):

- "A split of Device Control and Data Access into two settings: (1) System & App Protection Override, and (2) Accessibility"
- "A single method for granting permissions by selecting the requesting app from a list"
- "Guidance to encourage users to grant access to just the specific apps (for System & App Protection Override) ..."
- "The option for users to configure apps to ask every time they require access"
- "A transparency indicator when a requesting app is controlling another app using System & App Protection Override"
- "Developers should be prepared to adjust how they onboard users and make sure their apps can gracefully handle having access to only a limited set of folders or apps ... Users will see these updates when approving new app permission requests. All app permissions previously granted by users will remain in effect."
- "Developers of apps that use ... the new Accessibility settings to provide assistive technologies, can request entitlements to deliver the same experience for new installations that they offered before macOS 27.3. Currently, known apps aren't affected and will keep the same experience without an entitlement. Additional entitlement details will be available soon."

Apple support article 149699, published 2026-11-16 ([link](https://support.apple.com/en-us/149699)):

- "When you give an app System & App Protection Override, you can choose specific apps for it to control. If you allow it to bypass system protections instead, it can fully control your Mac and apps ... It can also see every window and app, including ones in the background, and capture every keystroke."
- The prompt the user sees depends on the app: an Allow / Don't Allow choice "for some apps, such as ... screen readers and voice control tools that ask for Accessibility", or **Choose Apps** "for other apps that ask for ... System & App Protection Override".
- "For System & App Protection Override, choose whether the app needs to ask for your permission before it controls each app. Use the menu next to each app to choose **Ask First** or **At Any Time**."
- The full grant goes through **Bypass System Protections**, then a checklist ("Read, Change, Delete, and Export All Your Data; View Hidden and Recently Deleted Photos; Browse As You on Websites; Control Your Mac, Apps, and Settings; and Monitor Everything You Do"), then "Allow System & App Protection Override" and a password.
- To narrow a full grant: "Remove the app's access, then click the Add button (+) to add the app again."
- Label note: Apple and DTS forum post 860768 say "Bypass System Protections". VoiceInk and LinguaX instruct "Override System Protections". The button text may differ by sheet or build, so Halo's copy should describe the option ("the one that lets Halo control all apps, not Choose Apps") instead of quoting one label **[M]**.

Quinn (DTS, forum [857997](https://developer.apple.com/forums/thread/857997), about 2026-11-23):

- "AFAIK we've not removed any functionality here, but rather reorganised how we gate access to that functionality."
- "Input Monitoring is intended to allow for ... input monitoring, so it lets you see events but not post them. This corresponds to CG's `.listenOnly` option."
- "There's actually a separate TCC service for this, `PostEvent`. Annoyingly, this has never showed up as a separate item in System Settings. Rather, it's always been accounted for under Accessibility ... The difference now is that Accessibility is reserved for assistive technology products and other products that uses these facilities are listed under System & App Protection Override."
- "my understanding is that 27.3b2 has a bug that is causing problems for folks who rely on the `PostEvent` privilege". In thread [858535](https://developer.apple.com/forums/thread/858535) he says of FB25626409 that "the fix isn't in any seeded version of macOS". The beta 3 kernel was built 2026-11-17 (ipsw-diffs), so beta 3 probably does not contain that fix **[L]**.

Apple Device Management docs ([PPPC Services](https://developer.apple.com/documentation/devicemanagement/privacypreferencespolicycontrol/services-data.dictionary)): the PPPC `Accessibility` key is "Deprecated: macOS 27+", replaced by the `Privacy` key of the declarative `com.apple.configuration.app.settings` configuration. `ListenEvent` "can't grant access ... it can only deny it". `PostEvent` covers sending "CGEvents to the system event stream". A managed Accessibility default on 27.0.1 does **not** cover PostEvent (forum 858535) **[H for the docs; M for the 858535 behavior]**. This matters only for enterprise deployment.

---

## 3. Grant matrix: what each Halo operation needs

"Full" means SAPO granted with Bypass/Override System Protections, or a grant carried over from before 27.3 (both VoiceInk #1089 and Cindy observed that pre-27.3 grants behave as full). "Choose Apps" means a SAPO grant limited to selected target apps, each set to Ask First or At Any Time.

| # | Operation | macOS 26.x | 27.0 to 27.2.1 | 27.3 Full | 27.3 Choose Apps | 27.3 Input Monitoring only (no SAPO) | Conf. / sources |
|---|---|---|---|---|---|---|---|
| 1 | **Listen-only `CGEventTap`** seeing Fn/Globe (`flagsChanged`, keycode 63) and modifier-only hotkeys while Halo is in the background | Input Monitoring (ListenEvent) **or** Accessibility | Same; Accessibility is labeled "Device Control and Data Access" | Works. The full grant includes "capture every keystroke", and BetterDisplay's maintainer wrote "Input Monitoring is not be needed" [sic] with full access | Choose Apps does not provide global listening (LinguaX: the system "does not deliver those system-wide events"). Add Input Monitoring. | **Works.** For Hex's Left Option hold-to-talk on 27.3 b2, "Recording only started working after this [Input Monitoring] was granted", with no SAPO entry. Cindy's modifier listener is listen-only plus Input Monitoring. In XMI's test, `keyDown`/`keyUp` reached a background app only with Input Monitoring, and `flagsChanged` without Input Monitoring arrived only while the app was frontmost. | **M** overall. **L** for Fn specifically: no public 27.3 test pressed Fn, but it uses the same `flagsChanged` path. [857997](https://developer.apple.com/forums/thread/857997), [Hex #2751](https://github.com/anomalyco/hex/issues/2751), [Cindy doc](https://github.com/makecindy/cindy/blob/main/docs/dev-rules/macos-system-permissions.md), [BetterDisplay #6075](https://github.com/waydabber/BetterDisplay/issues/6075) |
| 2 | **Active `.defaultTap`** (can swallow Fn and Esc) | Accessibility (PostEvent is counted under it) | Same. With an MDM-managed Accessibility grant, a separate PostEvent consent prompt appears on first use (27.0.1). | Works (VoiceInk's shortcut worked again after re-adding with the full option) | **Does not work.** "A limited 'Choose Apps' grant doesn't allow the tap; only 'Bypass System Protections' works" (860768). VoiceInk: "No key events reach the tap". Cindy reports the tap "can be created" but does not say it receives other apps' events. | XMI: "defaultTap fails for any combination of events, regardless of InputMonitoring". Hex 3.4.0, whose key tap is `.defaultTap`, appeared to work with Input Monitoring only (#2751). **Conflicting.** | **M/H** that a working active tap needs Full. [860768](https://developer.apple.com/forums/thread/860768), [VoiceInk #1089](https://github.com/Beingpax/VoiceInk/issues/1089), [858535](https://developer.apple.com/forums/thread/858535) |
| 3a | **`CGEventPost` of Cmd+V** at `.cghidEventTap` / session tap | Accessibility | Device Control and Data Access | Works (blue indicator expected, section 7) | **Silently dropped, even when the target is chosen and frontmost.** `AXIsProcessTrusted()` true, `CGPreflightPostEventAccess()` false | Dropped. Hex: "transcribes to History but never pastes" | **M/H.** Cindy matrix (b2 26C5047e, 2026-11-24), [VoiceInk #1089](https://github.com/Beingpax/VoiceInk/issues/1089) (`accessibility=true ... postAccess=false`), [LinguaX](https://linguax.app/blog/macos-27-3-permissions-linguax), [Hex PR #2757](https://github.com/anomalyco/hex/pull/2757) |
| 3b | **`CGEventPostToPid`** (Cmd+V or text sent to one process) | Accessibility | Same | Works | **Delivered to chosen apps' pids. Unchosen apps receive nothing and no error is returned.** Scroll-wheel events are dropped even to chosen pids. Mouse clicks reach the app but do not activate controls. | Dropped (presumed) | **M** (single source: Cindy hands-on, b2), used in Cindy's shipping helper `postCommandV(targetPid:)` |
| 4 | **AX reads**: focused element, `kAXSelectedTextAttribute`, about 500 chars before the caret (`kAXValue` plus `kAXSelectedTextRange`, or parameterized string-for-range), window title | Accessibility | Same | All apps | **Chosen apps: works. Unchosen: -25211 (`kAXErrorAPIDisabled`) at once.** The system-wide element's `AXFocusedApplication` returns -25204 even when a chosen app is frontmost; asking the target app element for `AXFrontmost` works. An **Ask First** target returns -25211 on the first read and shows "Allow ... to temporarily control ...?"; after "Allow Until Tomorrow" the per-target check is true at once and a retry succeeds. | Denied | **M.** Cindy matrix; [860570](https://developer.apple.com/forums/thread/860570) (same prompt). Beta 2 HIServices strings list per-app rights `CopyAttributeValue`, `SetAttributeValue`, `PerformAction`, `PostKeyboardEvent` **[L]** |
| 5 | **AX write** `kAXSelectedTextAttribute` (insert at caret) | Accessibility | Same | Works | Probably works for chosen apps and fails for unchosen ones, like reads (`SetAttributeValue` is in the per-app rights list; Cindy still uses AX for focus and press on chosen apps). **Nobody has published a test.** | Denied | **L/M** |
| 6 | Unicode typing (`CGEventKeyboardSetUnicodeString` plus post) | Accessibility | Same | Works | HID path dropped; pid path delivered to chosen apps (Cindy: "keys and text" arrive) | Dropped | **M** |

What this means for Halo's two core features:

- **Hotkeys need Input Monitoring, not SAPO**, as long as Halo stays listen-only. This is the one capability that is not scoped per app and does not need the frightening SAPO sheet **[M]**.
- **Insertion into "any app" needs the full SAPO grant.** With Choose Apps, Halo can insert only into the chosen apps, and only through `CGEventPostToPid` or AX, never through the HID paste that every Mac dictation app uses today **[M]**.

---

## 4. Detecting the grant (and why each old check is now wrong)

| Check | 26.x / 27.0 to 27.2 | 27.3, no SAPO | 27.3, Choose Apps | 27.3, Full | Notes |
|---|---|---|---|---|---|
| `AXIsProcessTrusted()` | true when granted | false | **true** (if any app is chosen) | true | Cannot tell Choose Apps from Full. On older systems it can stay true after removal (DTS 2023, forum [735204](https://developer.apple.com/forums/thread/735204), cited by report 07) |
| `AXIsProcessTrustedWithOptions([TargetBundleIdentifier: "*"])` | Key and constants do not exist (`dlsym` returns nil; verified on 26.1) | false | **false** | **true** | `"*"` is the value of `kAXTrustedCheckTargetAllApplications` (VoiceInk hard-codes it; the beta 2 HIServices strings include `"AXTrustedCheckOptionTargetBundleIdentifier"` and `"*"`) |
| `AXIsProcessTrustedWithOptions([TargetBundleIdentifier: bundleID])` | n/a | false | true for chosen apps, false otherwise | true | Accurate per target (Cindy). An Ask First target reads false until a temporary allow |
| `CGPreflightPostEventAccess()` | true when granted | false | **false** | true | **Keeps its launch-time answer**, so a grant made while the app runs reads false until relaunch (VoiceInk, Hex) |
| `CGPreflightListenEventAccess()` | true with Input Monitoring or Accessibility | Input Monitoring | Input Monitoring | likely true | Hex observed stale answers on 26.x; treat delivered events as proof (report 07) |

Live behavior: VoiceInk tested on 27.3 that "a grant made while VoiceInk runs works at once: the shortcut tap rebuilds on its own and Cmd+V lands. Only CGPreflightPostEventAccess() keeps its launch-time answer" (commit 7c3f8b3, 2026-11-28) **[M]**. Hex and VoiceiQ ship a "restart once" flow because they gate on the preflight; that flow is untested on a 27.3 device **[M]**.

Detection code below. It was compiled and run on this Mac (macOS 26.1, Swift 6.2, `-swift-version 6`); output: `per-target constants present: false false`, `scope: full`, `trusted(for frontmost): nil`. Per-target logic adapted from Cindy (Apache-2.0); VoiceInk's GPL code was only read.

```swift
import AppKit
import ApplicationServices

enum ControlScope: String, Sendable { case notGranted, chosenAppsOnly, full }

enum ControlPermission {
    /// Resolved at run time so the 26.x and 27.2 SDKs build; nil before macOS 27.3.
    private static func axConstant(_ name: String) -> String? {
        guard let h = dlopen(nil, RTLD_NOW), let sym = dlsym(h, name) else { return nil }
        return sym.assumingMemoryBound(to: Unmanaged<CFString>?.self).pointee?.takeUnretainedValue() as String?
    }
    static let targetKey = axConstant("kAXTrustedCheckOptionTargetBundleIdentifier")
    static let allApps = axConstant("kAXTrustedCheckTargetAllApplications")

    /// Live, never prompts. nil before 27.3 (no per-target model there).
    static func trusted(for bundleID: String?) -> Bool? {
        guard let targetKey, let allApps else { return nil }
        // "AXTrustedCheckOptionPrompt" is kAXTrustedCheckOptionPrompt's value; the literal keeps Swift 6 strict mode happy.
        let opts = ["AXTrustedCheckOptionPrompt": false, targetKey: bundleID ?? allApps] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    /// Never use CGPreflightPostEventAccess() for this: it keeps its launch-time answer.
    static var scope: ControlScope {
        guard AXIsProcessTrusted() else { return .notGranted }
        switch trusted(for: nil) {
        case nil, true?: return .full            // pre-27.3 grant semantics, or 27.3 full SAPO
        case false?:     return .chosenAppsOnly  // passes AXIsProcessTrusted() but HID-posted events are dropped
        }
    }
}
```

Once the project moves to the Xcode 27.3 SDK, replace the `dlsym` lookup with the real constants behind `if #available(macOS 27.3, *)`. This does not change the toolchain decision in report 08: Xcode 27.2 works with the run-time lookup.

---

## 5. Can Halo still trigger a prompt?

| Request | 26.x | 27.0 to 27.2 | 27.3 beta 2 | Conf. / source |
|---|---|---|---|---|
| `AXIsProcessTrustedWithOptions([prompt: true])` | Alert ("Open System Settings / Deny") and adds the app to the list | Same; the list is "Device Control and Data Access" (drag-in also works, Hex #350 on 27.0.1) | **No alert, app not added**; same with the target key set to a bundle ID or `"*"` (FB25788262) | **H** for b2: [860570](https://developer.apple.com/forums/thread/860570), [860768](https://developer.apple.com/forums/thread/860768), VoiceInk comment "the request shows no prompt and doesn't add VoiceInk to the list", XMI in [857997](https://developer.apple.com/forums/thread/857997) |
| Targeted request after the user added Halo with Choose Apps and an **Ask First** target | n/a | n/a | "Allow ... to temporarily control ...?" with "Allow Until Tomorrow", on the first use per target | **M**: 860570, Cindy |
| `CGRequestPostEventAccess()` | Prompt | Prompt | **Unverified.** Hex and VoiceiQ call it "so macOS can list" the app and show "its Privacy & Security notification", but both say this never ran on a 27.3 device. Hex PR #2565 says apps are added "with + or from the Privacy & Security notification" (from a tester's screen recording). 860768 asks Apple whether it is supported; no reply yet. | **L** |
| `CGRequestListenEventAccess()` | Alert "would like to receive keystrokes from Any Application" (26.6.2) | Presumably the same | **No alert** (27.3b2, unsigned, unsandboxed test app) | **M**: XMI in 857997 |
| Drag the app into the list | Works | Works | **Refused** (no drop target) | **M**: [Hex PR #2565](https://github.com/anomalyco/hex/pull/2565), [LinguaX](https://linguax.app/blog/macos-27-3-permissions-linguax) |
| "Recently Requested" or "recently denied" apps under **+** | n/a | n/a | **Beta 3 only**, from strings: `ACCESSIBILITY_ADD_MENU_RECENTLY_REQUESTED`, `"Add pressed: a recently denied app."`, `recentlyDeniedApplications`. Making a request (or attempting control and being denied) may put Halo one click away. | **L**: ipsw-diffs SecurityPrivacyExtension b2 to b3 |

Practical reading: on 27.3, Halo should still call the request APIs once (they are harmless, may produce a notification, and may feed the beta 3 "Recently Requested" menu). But the onboarding must assume **no prompt** and walk the user through **+** by hand, as VoiceInk, Hex, LinguaX and Cindy now do.

---

## 6. Deep links (`x-apple.systempreferences`)

Apple's position: the `Privacy_*` anchors are undocumented implementation details. The exception is `Privacy_AllFiles`, which is documented in the `es_new_client` doc comment in `ESClient.h` (Quinn, [761314](https://developer.apple.com/forums/thread/761314), [858112](https://developer.apple.com/forums/thread/858112)).

| URL | 26.x | 27.0 to 27.2.1 | 27.3 beta 2 | Conf. / source |
|---|---|---|---|---|
| `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` | Accessibility | **Device Control and Data Access** (works on 27.0; the anchor is still in 27.2.1 search terms) | **Opens the SAPO list** (VoiceInk tested on 27.3; Cindy verified the landing page by window and page title; 860570 uses it) | **M/H**: [Sorla #74](https://github.com/markstrom/sorla/issues/74), [StableBar #738](https://github.com/Seb-GRAF/StableBar/pull/738), [VoiceInk](https://github.com/Beingpax/VoiceInk/blob/main/VoiceInk/Infrastructure/SystemIntegration/Accessibility/ControlPermission.swift), [Cindy doc](https://github.com/makecindy/cindy/blob/main/docs/dev-rules/macos-system-permissions.md) |
| `...?Privacy_ListenEvent` | Input Monitoring | Input Monitoring (not separately tested) | Input Monitoring (Cindy) | **M** |
| `...?Privacy_ScreenCapture` | Screen Recording | same | Works (Cindy) | **M** |
| `...?Privacy_AllFiles` | Full Disk Access | same | **Broken: lands on the Privacy & Security root** (FB25625724, FB25628816, FB25726270, FB25748179) | **H** (858112, several reporters, DTS acknowledged) |
| `...?Privacy_AccessibilityApps` | n/a | n/a | New string in beta 2 (`TCCServiceAccessibilityApps`), probably the new assistive-tech Accessibility list. **Untested.** Halo does not need it unless it gets the entitlement. | **L** |
| `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility` | ? | ? | "fails to do anything" (XMI) | **M** |

Caveats: (1) Cindy found that if System Settings already shows a sub-sheet (for example the Wi-Fi details), the open call "succeeds" but the window stays where it was. Opening Settings in a fresh state, or telling the user to close sheets, avoids this **[M]**. (2) Beta 3 adds log strings for "Deep link to an app's sheet", which suggests a link that opens one app's detail sheet may exist. The URL format is unknown **[L]**. (3) Keep a fallback to the Privacy & Security root, and always show a written path ("Privacy & Security > System & App Protection Override > +").

---

## 7. The transparency indicator

**What it is:** A blue icon "that looks like a stack behind a cursor" in the menu bar, or in the Dynamic Island on PROLED MacBook Pros. Clicking it lists the apps that hold SAPO ([Macworld, 2026-11-18](https://www.macworld.com/article/3289705/apple-has-a-handy-new-menu-bar-icon-in-macos-27-3-heres-what-it-does.html); [Gruber, 2026-11-23](https://daringfireball.net/2026/11/a_week_with_the_new_privacy_controls_in_macos_273)). Cindy found it lives in a full-screen, level-26 MenuBarAgent window (`ax-center-hud-window`) **[M]**. Halo's HUD at `.screenSaver` level sits above it.

**When it fires (best evidence):**

- Apple, 27.3 beta 2 Known Issue, listed as **Fixed** in beta 3 (192728601): "Apps that use the CoreGraphics API to post input events, such as mouse and keyboard events, might not display a live activity properly. This issue does not affect apps that use the Accessibility API or apps that install listening event taps." Read plainly, **posted events, AX API use and listening event taps all produce the live activity**, and from beta 3 posted events show it reliably **[H for the wording; M for the reading]**.
- Gruber had eight indicators at once (Keyboard Maestro Engine, Moom, System Events) and says utilities that run "all of the time" keep it on continuously **[M]**.
- BetterDisplay (2026-11-17) added a permissionless method to avoid "its persistent access indicator". Its notes say the Input Monitoring method "may still show the ugly nag indicator", and the Full Access method "has the nag indicator" **[M/L]**.
- The beta 3 TCC and SkyLight binaries add `tcc_authorization_notify_live_activity_of_access`, `live_activity_notify_of_routing` and the log line "Not notifying live activity for access ...: no app target named by an audit token". Reports are made per access to a target app and are rate-limited (`live_activity_reported_at`, `find_oldest`) **[L]**.

**Answer to "does it fire on every synthetic paste?":** Expect **yes**, from beta 3 on, for a SAPO-based paste. AX context reads probably trigger it too. Whether Halo's always-on listen-only tap (Input Monitoring, no SAPO) keeps it lit continuously is **unknown and is the single biggest UX risk in this report**. Test it first.

**Turning it off:** 9to5Mac's beta 2 workaround (`sudo defaults write /Library/Preferences/FeatureFlags/Domain/TCC AX_TRANSPARENCY_INDICATOR -dict Enabled -bool false` plus a reboot; [9to5Mac 2026-11-17](https://9to5mac.com/2026/11/17/how-to-hide-the-new-macos-27-3-menu-bar-indicator/)) depends on a feature flag that beta 3 removed from HIServices and from the TCC feature-flag domain **[L]**. The author no longer recommends it. Halo must never suggest it.

---

## 8. The assistive-technology entitlement and "known apps"

- **Status:** announced, not available. "Additional entitlement details will be available soon" (2026-11-16). No new post on the developer news feed through 2026-11-30, and no entry in the Bundle Resources entitlement index **[H]**.
- **Likely key:** beta 2 System Settings contains `com.apple.developer.assistive-technology` next to "Found %ld real accessibility apps with the entitlement" and `ACCESSIBILITY_REAL_AX_APP_*` strings **[L/M]**. An app with it would appear in the new **Accessibility** list with a plain Allow / Don't Allow prompt (support 149699), not in SAPO with Choose Apps.
- **Does a dictation app qualify?** Unknown. Apple names "screen readers and voice control tools". The new Accessibility pane says "Only apps with an Accessibility designation, such as screen readers and voice control tools, appear here" (Hex #2751). A dictation app with real hands-free and motor-accessibility value (voice typing, voice commands, editing by voice) can make a good-faith case. But Apple framed the whole change around AI agents and data exposure, and the entitlement exists to preserve "the same experience ... before macOS 27.3" for assistive products. Halo is primarily a productivity tool **[L]**.
- **How to request:** No form exists yet. By analogy with other managed capabilities (for example Endpoint Security), expect a request form on developer.apple.com, followed by a provisioning profile that carries the entitlement for Developer ID distribution **[L]**. Action: watch the developer news feed, and prepare a short accessibility use-case statement (hands-free text entry, RSI and motor impairments, Voice Control parity) for when the form opens.
- **Unknowns:** whether entitled apps also skip the indicator (Apple exempts its own processes through a private `com.apple.private.accessibility.display-in-use-shield.exempt`), and whether the entitlement covers PostEvent or only AX **[L]**.
- **"Known apps":** beta 3's `tccd` downloads a MobileAsset `com.apple.MobileAsset.TCC.SubjectLists` (`TCCSubjectLists.plist`) and logs "Default Allow for: Client ... for target ..., which is allowed by default". Apple can therefore update the "known apps" list remotely **[L]**. A new app like Halo will not be on it (report 02 verification agrees). A MacRumors commenter claims known apps still see the warning **[L]**.
- **Grandfathering:** "All app permissions previously granted by users will remain in effect". Pre-27.3 grants behave as full SAPO (VoiceInk #1089 reporter; Cindy) **[M]**. Halo users who grant on 27.2 and then upgrade keep full access. Do not build a strategy on that.

---

## 9. Pasteboard privacy (27.2+) and synthetic paste

- **Facts:** `NSPasteboard.AccessBehavior` (macOS 15.4+). `.default`: "The default behavior for the General pasteboard is to ask upon programmatic access ... Once programmatic pasteboard access triggers the first pasteboard access alert, the state automatically changes to `.ask`". `.ask` and `.alwaysDeny`: "access that is both user originated and paste related will always be allowed, and will not result in a notification" ([Apple docs](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.enum)) **[H]**. 27.2 removed the developer-preview default **[H]**.
- **Is it enforced by default on 27.2 or 27.3?** **Unconfirmed.** A kopi spike (2026-10-11/12) found that on 27.0.1, without the flag, `accessBehavior` was `.alwaysAllow` and reads worked "even when System Settings says Ask". With the flag on, 27.0.1 **hung** pasteboard reads instead of alerting, because the Trusted UI service was not registered ([kopi spike](https://github.com/code-devanshu/kopi/commit/b40e88db15137ad041e2427683ab5780305aa989)) **[M for 27.0.1]**. The 27.2 retest is still open ([kopi #21](https://github.com/code-devanshu/kopi/issues/21), [OneShot #15](https://github.com/admax12959/OneShot/issues/15)). A Parallels forum post (2026-10-01, during the 27.2 betas) blames the removal for broken clipboard features but shows no alert **[L]**. The 27.0 to 27.2 feature-flag diffs show no pasteboard-related flag flip, which is weak evidence against a flag-driven switch-on **[L]**.
- **On this Mac (26.1):** `NSPasteboard.general.accessBehavior` returned raw value 2 (`.alwaysAllow`) for a command-line probe, so the feature is not enforced here **[H, local]**.
- **Synthetic Cmd+V:** no source documents or tests whether a paste triggered by a posted Cmd+V counts as "user originated". In March 2026, Gui Rambo said the preview default moves an app's main menu into a separate system process (cited by Tsai), so the "is this a user paste" decision is made by a trusted process that may be able to tell posted events from hardware ones **[L]**. **If it does not count, the alert would name the target app** ("Slack is trying to access the pasteboard"), because alerts belong to the reading process (docs and preview reports) **[M for which app is named]**.
- **Halo's own snapshot read** (for clipboard restore) is plainly a programmatic read, and would alert under Halo's name once enforcement lands **[H by the docs]**. In the preview, an unanswered read blocked the main thread for about 60 s (26.6.2) or indefinitely (27.0.1), and on 27.0.1 `accessBehavior` called off the main thread aborted the app (kopi) **[M]**.

Design consequences are in section 12.7.

---

## 10. When does 27.3 ship?

- Cadence so far: beta 1 on 2026-11-03, beta 2 on 2026-11-16, beta 3 on 2026-11-30 (Apple RSS) **[H]**. 27.2 went from beta 1 to release in 6 weeks (4 betas plus an RC, 2026-09-16 to 2026-10-26).
- 9to5Mac, as relayed by [Karlobag](https://karlobag.eu/tehnologija/macos-27-3-beta-3-donosi-nove-kontrole-privatnosti-te-siri-mogucnosti-siri-safar-iejns/), expects the final release "during December 2026" **[L, secondhand]**.
- Signals that more betas are needed: Apple has not delivered the promised entitlement details, and DTS said the PostEvent fix (FB25626409) was not in any seeded build as of about 2026-11-23 **[M]**.
- **Estimate:** release between mid-December 2026 and late January 2027 **[M/L]**. Plan as if 27.3 is generally available before Halo v1. Do not wait for 27.3 to settle before building the scope-aware design: Apple's framing ("Users will see these updates when approving new app permission requests") and the beta 3 removal of the feature flags both point to this being the shipping model **[M]**.

---

## 11. What other apps did (with dates and licenses)

| App (license) | Date | What it does on 27.3 | Takeaway for Halo |
|---|---|---|---|
| **VoiceInk** (GPL-3.0, study only) `ControlPermission.swift` | 2026-11-28 (commits 0586526, 7c3f8b3) | Three-state status (granted / chosenAppsOnly / notGranted) using `AXIsProcessTrusted()` plus `AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionTargetBundleIdentifier": "*"])`. Names the list per OS. Shows step-by-step + instructions ("Choose Override System Protections, not Choose Apps"). Refuses paste and typing without full access, **before touching the clipboard**. No restart needed. | Same detection. Copy the *behavior*, not the code |
| **VoiceInk issue #1089** | 2026-11-23 | Choose Apps (Mail plus VoiceInk) with Accessibility, Microphone and Input Monitoring: shortcut (`.defaultTap`) never fires; paste into Mail never lands; diagnostics `accessibility=true listenAccess=true postAccess=false`. Re-adding with the full option fixes both. Pre-beta grants "appear to have been migrated to the full override". | Choose Apps is not enough for an HID paste or an active tap |
| **Cindy** (Apache-2.0) `macos-system-permissions.md`, `macos-text-insertion-helper.swift` | Tested 2026-11-24 on 26C5047e | Hands-on matrix (section 3). In production: with Choose Apps, sends Cmd+V with `CGEventPostToPid` to the target **if** the per-target check passes, else returns `appNotAllowed` before touching the clipboard. Looks up the constants with `dlsym`. Hotkeys: listen-only tap plus Input Monitoring. | **The only public evidence that Choose Apps can still work for a dictation app** (pid-targeted posting). Adapt with attribution |
| **Hex** (MIT) #2751, PR #2757, PR #2565 | 2026-11-23/24 | #2751: Input Monitoring alone made the hotkey work; paste failed; the Accessibility pane "has no Add button" and lists only designated apps; 84 apps were set to Ask First under SAPO. PR #2757 gates paste on `CGPreflightPostEventAccess()`, calls `CGRequestPostEventAccess()`, offers one restart. PR #2565 drops the drag tile because the list refuses drops. | Input Monitoring keeps hotkeys alive; refuse before touching the clipboard. Prefer the live AX check over a preflight plus restart |
| **Handy** (MIT) | as of 2026-11-30 | No 27.3-specific change yet (last permission change: revert #2552, 2026-11-24) | Not a reference for 27.3 |
| **BetterDisplay** #6075, #6077 | 2026-11-17 | Added "Standard" (no permission, no indicator) and "Input Monitoring" methods for media keys; "Full Access" keeps the indicator. Notes collisions with other keyboard utilities as "more and more apps probably switch to avoid the constant transparency icon". | The indicator is a real adoption problem; narrower permissions are worth engineering |
| **LinguaX** guide | 2026-11-18, updated 2026-11-30 | Needs full SAPO; Choose Apps "does not deliver those system-wide events"; "macOS no longer shows a request prompt"; drag does not work | Corroborates sections 3 and 5 |
| **VoiceiQ** (Apache-2.0) PR #75 | 2026-11-26 | Ports Hex's approach; untested on 27.3 | Low weight |

Competitors such as Wispr Flow and Raycast "paste normally" on a 27.3 machine (Hex #2751). That is most likely through grants carried over from before 27.3 or "known app" status. It is not evidence of a different API **[L]**.

---

## 12. Recommendations for Halo

### 12.1 Hotkeys

1. **Default to a listen-only `CGEventTap` that needs Input Monitoring**, on a dedicated thread, as report 07 section 4.3 describes. On 27.3 it is the only global-input capability that works without SAPO and is not scoped per app **[M]**.
2. **Do not keep a `.defaultTap` alive** (07 verification: the revocation hang FB24619068). On 27.3 it also needs **full** SAPO and fails under Choose Apps **[M/H]**.
3. **Fn/Globe cannot be swallowed** by a listen-only tap. Keep 07's onboarding step that sets "Press 🌐 key to: Do Nothing" **[M]**.
4. **Esc to cancel:** a listen-only tap sees the Esc `keyDown` (with Input Monitoring) but the key also reaches the target app. Try a temporary Carbon `RegisterEventHotKey` for Esc during recording only. It needs no TCC grant and consumes the key, but 07 verification doubts bare-Esc registration, so spike it **[L]**. If it fails, accept the leak, or make cancel a modifier chord.
5. **Indicator contingency:** if testing shows that an Input-Monitoring listen tap keeps the indicator lit permanently, spike permissionless modifier polling (`CGEventSourceFlagsState(.hidSystemState)` or `NSEvent.modifierFlags` at about 100 Hz for Fn and Right Option). Test whether it needs a grant and what latency it adds **[L]**. Keep Carbon hotkeys for key combos (no grant).

### 12.2 Text insertion: decide by scope, per dictation

Run the order below at insertion time and log every decision (02's recommendation). **Check before touching the clipboard** (VoiceInk, Hex and Cindy all converged on this).

1. `SecureEventInput` is on: do not insert. Copy to the clipboard and show the HUD notice (07).
2. Compute `scope` (section 4) and the target's `bundleIdentifier` and `pid` from `NSWorkspace.shared.frontmostApplication`. **Do not** use the system-wide `AXFocusedApplication`, which fails under Choose Apps.
3. **scope = full** (26.x, 27.0 to 27.2, or 27.3 full or carried-over grant): keep 07's TL;DR order. Use an AX `kAXSelectedTextAttribute` write only for allowlisted native text views, with read-back. Otherwise paste through the clipboard and an HID-tap Cmd+V (private event source, layout-aware keycode), then Unicode typing per app. Each control action will light the indicator on 27.3 (section 7).
4. **scope = chosenAppsOnly** (27.3): check the target with `trusted(for: bundleID)`.
   - Allowed: AX write for allowlisted apps, otherwise clipboard plus **`CGEventPostToPid(pid)`** Cmd+V (Cindy's working path). Never use the HID tap here; it is dropped silently.
   - Not allowed, or AX returns -25211: clipboard only, plus a HUD line such as "Copied. Halo isn't allowed to type into Slack. Press ⌘V, or allow Slack in System Settings". Treat -25211 on an Ask First target as "pending": do not loop, because macOS has just shown its own "Allow ... temporarily" alert.
5. **scope = notGranted:** clipboard plus HUD ("press ⌘V"), and a persistent "Enable typing into apps" call to action.
6. Verify every insertion that matters (AX read-back, or a lazy-promise read receipt) and mark unconfirmed results. Receipts are unreliable (02 verification), so never let a receipt decide whether the user's text is kept.

This replaces the CLAUDE.md line proposed in 07 section 16 ("AX first, then paste, then typing"). The order depends on scope and OS, and the clipboard is touched only after the control check passes.

### 12.3 Onboarding: three flows, chosen at run time

- **macOS 26.x:** 07 section 3.2 as written (Accessibility, `AXIsProcessTrustedWithOptions(prompt: true)`, `Privacy_Accessibility`, Input Monitoring only as a fallback).
- **macOS 27.0 to 27.2.x:** the same flow, but name the list **"Device Control and Data Access"** everywhere (copy, VoiceOver labels, help) **[H]**.
- **macOS 27.3+:**
  1. Microphone (unchanged).
  2. **Hotkey: Input Monitoring.** It is now *required*, not a fallback. Call `CGRequestListenEventAccess()` (it may show nothing), create the listen tap (which may register Halo in the list), open `...?Privacy_ListenEvent`, show "turn on Halo", then run a live "hold Fn and say hello" test. Delivered `flagsChanged` events count as proof regardless of the preflight value.
  3. **Typing into apps: System & App Protection Override.** Explain the choice in plain words. The full option means "Halo can type into every app (recommended for dictation)". Choose Apps means "Halo types only into apps you pick; elsewhere it copies to the clipboard". Before opening Settings, call `CGRequestPostEventAccess()` and `AXIsProcessTrustedWithOptions(prompt: true)` once, because they may surface Halo under "Recently Requested" (beta 3). Then open `...?Privacy_Accessibility` and show a compact floating guide next to the Settings window (not a drag tile): "+ > Halo > choose the option that lets Halo control all apps > OK > Allow System & App Protection Override > password". Poll `scope` every 500 ms (live, no relaunch). If the result is `chosenAppsOnly`, say so and offer "Info (i) next to Halo > Control Your Entire Mac and All Apps" (VoiceInk wording) or keep Choose Apps by choice.
  4. **Set expectations for the indicator:** "While Halo types for you, macOS shows a blue indicator in the menu bar. That's expected." Never suggest hiding it.
  5. Every step can be skipped. Halo stays usable in clipboard-only mode.
- **Every flow:** never run `tccutil reset` from inside the app as a fix (Hex learned this drops a fresh grant). Detect stale state, and offer "Quit and reopen" only for checks known to be cached.

### 12.4 Health checks and diagnostics

- At launch, on wake, on app activation and at each dictation start: `scope`, the per-target check for the frontmost app (27.3), tap health (enabled, plus events seen recently), `IsSecureEventInputEnabled()`, `NSPasteboard.general.accessBehavior` (main thread only).
- A Diagnostics panel lists: OS regime and list names; control scope (Full / Chosen apps / Off); this app allowed (yes / no / ask first); hotkey listener (OK / no events / disabled); clipboard read (Allow / Ask / Deny / default); and `CGPreflightPostEventAccess` marked as "(launch-cached)".
- Telemetry stays local (Halo is offline). Record decision codes in the local log so users can export them for bug reports.

### 12.5 Process layout (resolves part of the isolation conflict)

TCC grants attach to the **responsible** app. To the best of my knowledge, XPC services embedded in Halo.app are attributed to Halo, while a separately launched helper app (a login item or an `LSUIElement` agent) is its own TCC client **[M]**. A separate helper that owns hotkeys and insertion (an idea floated in 07) would therefore make users add **two** apps through the SAPO warning flow and the Input Monitoring list. LinguaX explicitly avoids this ("single app process, so there is no separate helper to add"). **Keep the event tap, AX calls and event posting in Halo.app's process.** XPC services for ASR and LLM (02, 10, 11) are unaffected, because they need no TCC grants beyond what the host app holds (microphone capture also stays in the app).

### 12.6 Context reads and meeting detection (keep the indicator quiet)

- Read AX context (focused element, selected text, text before the caret, window title) **once per dictation, at start**, only when context is enabled, and only from the target app's own element. Under Choose Apps it works only for chosen apps.
- **Do not poll AX** for meeting detection. 07 section 9 proposes confirming meetings by AX window titles; on 27.3 that could keep the indicator on and, under Choose Apps, fail with -25211. Use Core Audio process objects (`isRunningInput` plus bundle ID) and `NSWorkspace` only **[M]**.
- Screen Recording is a separate grant. SAPO does not replace it, and it would add a third scary prompt. This strengthens 07's "avoid Screen Recording" position against the OCR proposals in 02, 03 and 11 **[M]**.

### 12.7 Clipboard

- Write with a lazy `NSPasteboardItemDataProvider` and the nspasteboard.org markers (02, 07). Writing does not alert.
- **Snapshot and restore only when `accessBehavior == .alwaysAllow`**, or when the OS predates 15.4. Otherwise skip the snapshot and leave the dictated text on the clipboard (state this in settings; it is how "paste last" works anyway). Never do a pasteboard content read on the dictation critical path; in the preview, unanswered reads blocked the main thread (kopi) **[M]**.
- Offer an optional "Restore my clipboard after dictation" toggle that explains the "Paste from Other Apps: Allow" setting once enforcement is confirmed.
- If the synthetic-paste test (12.8) shows target apps raising the alert, move AX insertion up the order wherever it verifies, and keep the clipboard paste as the fallback.

### 12.8 27.3 test matrix (run on beta 3 now, then on the RC)

The dev Mac is on 26.1. Use a spare Mac on 27.3 beta 3, or a macOS VM through Virtualization.framework (tart or UTM) restored from the beta 3 IPSW **[M]**. Sign test builds with the same Developer ID identity as release, because TCC grants are tied to the code signature, and on 27.3 every re-add costs a password and the warning flow.

| Grant state | Test |
|---|---|
| None / Input Monitoring only / Choose Apps (At Any Time) / Choose Apps (Ask First) / Full / carried over from 27.2 | 1) Listen-only tap: Fn (keycode 63), Right Option, Left Option hold, Esc `keyDown`, app in background. 2) `.defaultTap` creation, delivery and swallowing. 3) Cmd+V via HID tap, session tap and `CGEventPostToPid`. 4) Unicode typing via HID and pid. 5) AX read of focused element, selected text, value before the caret and window title, from the app element and from the system-wide element. 6) AX write of `kAXSelectedTextAttribute`. 7) Indicator: appears? persists? how long after the last action? does an Input-Monitoring-only listen tap light it? 8) Prompts from `AXIsProcessTrustedWithOptions`, `CGRequestPostEventAccess` and `CGRequestListenEventAccess`; whether Halo shows up under "Recently Requested". 9) Deep links with and without an open Settings sheet. 10) Live scope change while Halo runs (Choose Apps to Full and back). |
| Targets | TextEdit, Notes, Mail, Messages, Safari (192510863 fixed in b3), Chrome, Slack (Electron), VS Code, Terminal, iTerm2, Xcode, a Catalyst app |
| Pasteboard | On 27.2.1 and 27.3 b3, a fresh test target app with `accessBehavior == .default`: does a programmatic read alert? Then post Cmd+V to it (HID and pid) and record whether an alert names the target. Repeat with a clipboard manager (Maccy or Raycast) running. |

---

## 13. Effect on earlier report conflicts

| Conflict | Resolution from this research |
|---|---|
| **Hotkey tap type** (02: active `.defaultTap` plus Carbon; 07: listen-only) | **07 wins.** On 27.3 an active tap needs full SAPO and fails under Choose Apps. A listen-only tap with Input Monitoring works with or without SAPO **[M/H]**. Esc-swallowing stays an open spike. |
| **Text insertion order** (07 TL;DR paste-first; 07 section 16 AX-first; 01 prefer AX or typing; 02 clipboard promise with receipts) | Replace with the **scope-aware order** in 12.2: full scope keeps paste-first plus allowlisted AX (07 TL;DR); Choose Apps uses the per-target check, then AX or `CGEventPostToPid`; none means clipboard plus HUD. Receipts are diagnostics only (02 verification). |
| **Permissions onboarding** (07 section 3 assumes macOS 26 TCC; 02 reports the 27.x rename and split) | **Both are right for different OS ranges.** Three flows (12.3). Input Monitoring is **required** on 27.3, not a fallback. Report 02's verification is confirmed: users choose between Bypass/Override and Choose Apps, and there is no prompt. |
| **Process isolation** (02/10/11 XPC for ASR and LLM; 07's separate `LSUIElement` helper) | TCC adds a constraint: **the tap, AX and event posting must live in Halo.app** (one TCC identity). XPC services for models are unaffected **[M]**. |
| **Screen Recording** (07 avoid; 11, 02 and 03 OCR or snapshots) | 27.3 makes another frightening grant costlier. Keep it opt-in and off the default path **[M]**. |
| **Toolchain** (04, 05, 08, 09) | Not affected. The 27.3 constants are not in the 27.2 SDK, so use the run-time lookup in section 4. Report 08's Xcode 27.2 path stands. |

---

## 14. Proposed CLAUDE.md and README additions (for the orchestrator to merge; keep them current)

The user asked for a CLAUDE.md and a README that stay up to date. These lines are written to be pasted in, and the dates make it obvious when they need re-checking.

**CLAUDE.md, under "macOS permissions (re-verify on each macOS point release; last checked 2026-11-30 against 27.3 beta 3)":**

- Three regimes: macOS 26.x "Accessibility"; 27.0 to 27.2.x "Device Control and Data Access" (rename only); 27.3+ "System & App Protection Override" (SAPO) plus an assistive-only "Accessibility" list. Name the list by running OS version in all UI copy.
- Never infer control permission from `AXIsProcessTrusted()` alone. Use `ControlPermission.scope` (full / chosenAppsOnly / notGranted), which uses `AXIsProcessTrustedWithOptions` with `kAXTrustedCheckOptionTargetBundleIdentifier` (looked up with `dlsym`). Never use `CGPreflightPostEventAccess()` as a live check; it is launch-cached.
- Hotkeys are a listen-only `CGEventTap` that needs Input Monitoring. Do not add an active `.defaultTap`.
- Check control scope and the per-target permission **before** touching the pasteboard. Under Choose Apps, post to the target pid (`CGEventPostToPid`), never to the HID tap (events are dropped silently).
- Never read the general pasteboard's contents unless `accessBehavior == .alwaysAllow`; call pasteboard APIs on the main thread only.
- Keep event taps, AX and event posting inside Halo.app (one TCC identity). Do not add a separate helper app that needs its own grant.
- Do not poll AX in the background. On 27.3 each AX or control action can light the system transparency indicator.
- Never run `tccutil reset` from the app as a "fix".
- Settings deep links are undocumented. Use `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` (opens SAPO on 27.3) and `?Privacy_ListenEvent`, with a fallback to the Privacy & Security root and written instructions.

**README, a "Permissions" section** (user-facing; update when macOS changes):

- What Halo needs and why: Microphone (dictation); Input Monitoring (your hotkey); on macOS 27.3 and later, System & App Protection Override so Halo can type into other apps (older macOS calls it Accessibility or Device Control and Data Access). Everything is processed on device.
- How to grant it on macOS 27.3: System Settings > Privacy & Security > System & App Protection Override > + > Halo, then choose to let Halo control all apps (or Choose Apps to limit it; elsewhere Halo copies to the clipboard).
- The blue menu bar indicator is macOS telling you Halo is typing into another app. It is expected.
- Without these permissions Halo still transcribes, and puts the text on your clipboard.

---

## 15. Open questions

1. Does an always-on listen-only tap authorized by **Input Monitoring only** keep the 27.3 indicator lit? (Section 7; BetterDisplay says it "may".) This is the top risk; test first.
2. Does Fn (keycode 63) `flagsChanged` reach a background listen-only tap on 27.3 with Input Monitoring only? (Likely, by analogy with Left Option; not tested publicly.)
3. Does `CGEventPostToPid` Cmd+V work in Electron, Chromium and Catalyst apps under Choose Apps, and do they treat pid-posted key equivalents like HID ones?
4. Does an AX `kAXSelectedTextAttribute` write work for chosen apps under Choose Apps? Does it light the indicator?
5. Does `CGRequestPostEventAccess()` produce a Privacy & Security notification on 27.3? Does beta 3's "Recently Requested" menu list Halo after a request or a denied attempt?
6. Will the PostEvent bug fix (FB25626409) change Choose Apps behavior for the HID path before release? Quinn: "We should be able to nail this down once the fix for that bug ships."
7. Will Apple's assistive-technology entitlement accept a dictation and voice-control product, and does it remove the indicator or the Choose Apps scoping?
8. Is pasteboard privacy enforced by default on 27.2.1 or 27.3, and does a synthetic Cmd+V count as "user originated and paste related"?
9. Does an "Ask First" target accept `CGEventPostToPid` without the temporary-allow alert, or does posting also raise it?
10. What is the URL format of the beta 3 "Deep link to an app's sheet"?

---

## 16. Sources (primary first; dates as published or as observed on 2026-11-30)

**Apple**
- Developer news, "Updates to Device Control and Data Access, and Full Disk Access in macOS", 2026-11-16: https://developer.apple.com/news/?id=oqng0zjk
- Developer news, "Updates to Full Disk Access in macOS", 2026-10-02: https://developer.apple.com/news/?id=p6zjojqw
- macOS 27.3 beta 3 release notes (2026-11-30): https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes ; beta 2 version archived 2026-11-19: http://web.archive.org/web/20261119203158/https://developer.apple.com/tutorials/data/documentation/macos-release-notes/macos-27_3-release-notes.json
- macOS 27.2 release notes (186955507): https://developer.apple.com/documentation/macos-release-notes/macos-27_2-release-notes
- macOS 27 release notes (TCC database, 90775556): https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes
- Apple Support 149699, "If an app asks for Full Disk Access or System & App Protection Override on your Mac", 2026-11-16: https://support.apple.com/en-us/149699
- Releases RSS (build numbers and dates): https://developer.apple.com/news/releases/rss/releases.rss
- `NSPasteboard.AccessBehavior`: https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior-swift.enum
- PPPC Services (Accessibility deprecated in 27; PostEvent; ListenEvent): https://developer.apple.com/documentation/devicemanagement/privacypreferencespolicycontrol/services-data.dictionary
- DTS (Quinn) forum answers: https://developer.apple.com/forums/thread/857997 , https://developer.apple.com/forums/thread/858535 , https://developer.apple.com/forums/thread/858112 , https://developer.apple.com/forums/thread/761314
- Developer reports, 27.3 b2: https://developer.apple.com/forums/thread/860570 (FB25788262), https://developer.apple.com/forums/thread/860768 (FB25721881), https://developer.apple.com/forums/thread/860616

**Open-source code and issues**
- VoiceInk `ControlPermission.swift` (GPL-3.0), 2026-11-28: https://github.com/Beingpax/VoiceInk/blob/main/VoiceInk/Infrastructure/SystemIntegration/Accessibility/ControlPermission.swift ; issue #1089 (2026-11-23): https://github.com/Beingpax/VoiceInk/issues/1089
- Cindy (Apache-2.0) permissions doc and text-insertion helper, tested 2026-11-24 on 26C5047e: https://github.com/makecindy/cindy/blob/main/docs/dev-rules/macos-system-permissions.md , https://github.com/makecindy/cindy/blob/main/apps/desktop/native/voice-input/macos-text-insertion-helper.swift
- Hex (MIT) #2751 (2026-11-24): https://github.com/anomalyco/hex/issues/2751 ; PR #2757: https://github.com/anomalyco/hex/pull/2757 ; PR #2565: https://github.com/anomalyco/hex/pull/2565 ; #350 (27.0.1): https://github.com/anomalyco/hex/issues/350
- Handy (MIT) commit history through 2026-11-27: https://github.com/cjpais/Handy/commits/main
- BetterDisplay #6075 and #6077 (2026-11-17): https://github.com/waydabber/BetterDisplay/issues/6075 , https://github.com/waydabber/BetterDisplay/issues/6077
- VoiceiQ PR #75 (2026-11-26): https://github.com/Srini-B/voiceiq-dictation/pull/75
- Sorla #74 (2026-09-25): https://github.com/markstrom/sorla/issues/74 ; StableBar PR #738 (2026-11-17): https://github.com/Seb-GRAF/StableBar/pull/738
- kopi pasteboard spike (2026-10-12): https://github.com/code-devanshu/kopi/commit/b40e88db15137ad041e2427683ab5780305aa989 ; open retest #21: https://github.com/code-devanshu/kopi/issues/21
- pyobjc Xcode 27.3 b2 SDK metadata (2026-11-17): https://github.com/ronaldoussoren/pyobjc/commit/a14f2bd
- ipsw-diffs (MIT), 27.3 b1 to b2 and b2 to b3 (HIServices, SkyLight, TCC, tccd, SecurityPrivacyExtension, FeatureFlags): https://github.com/ipsw-diffs/macos-27/tree/main/diffs/27_3_26C5035r_vs_27_3_26C5047e , https://github.com/ipsw-diffs/macos-27/tree/main/diffs/27_3_26C5047e_vs_27_3_26C5056a

**Press and blogs** (secondary)
- Michael Tsai, "System & App Protection Override", 2026-11-17 (updates 2026-11-19, 2026-11-23): https://mjtsai.com/blog/2026/11/17/system-app-protection-override/
- John Gruber, "A week with the new privacy controls in macOS 27.3", 2026-11-23: https://daringfireball.net/2026/11/a_week_with_the_new_privacy_controls_in_macos_273
- 9to5Mac, indicator workaround, 2026-11-17: https://9to5mac.com/2026/11/17/how-to-hide-the-new-macos-27-3-menu-bar-indicator/
- Macworld, indicator, 2026-11-18: https://www.macworld.com/article/3289705/apple-has-a-handy-new-menu-bar-icon-in-macos-27-3-heres-what-it-does.html
- MacRumors, 2026-11-16: https://www.macrumors.com/2026/11/16/macos-27-3-full-desk-access/ ; beta 1, 2026-11-03: https://www.macrumors.com/2026/11/03/apple-releases-first-macos-golden-gate-27-3-beta/
- LinguaX, 2026-11-18 (updated 2026-11-30): https://linguax.app/blog/macos-27-3-permissions-linguax
- Karlobag (relaying 9to5Mac's December expectation), 2026-11-30: https://karlobag.eu/tehnologija/macos-27-3-beta-3-donosi-nove-kontrole-privatnosti-te-siri-mogucnosti-siri-safar-iejns/
- Tsai, pasteboard privacy preview, 2025-05-12 (comments through 2026-09-21): https://mjtsai.com/blog/2025/05/12/pasteboard-privacy-preview-in-macos-15-4/
- Parallels forum, 2026-10-01: https://forum.parallels.com/threads/problem-with-clipboard-macos-27.371175/

**Local evidence (this Mac, macOS 26.1 25B78, Swift 6.2)**
- `ControlScope.swift` in the scratch bench (`.../scratchpad/bench/gap-macos-27-3-permission-model/probe/`) compiled under `-swift-version 6`. Output: constants absent (nil), `scope: full`, `CGPreflightPostEventAccess: true`, `CGPreflightListenEventAccess: true`. A separate probe: `NSPasteboard.general.accessBehavior` raw value 2 (`.alwaysAllow`). Read-only; no events were posted and no settings were changed.
