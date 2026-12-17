# Examined Human for iPhone

The iPhone app is the Android app's twin: the same screens, coaches, dashboards and settings, for logging sessions, transactions and other daily entries away from your laptop. Save entries as drafts in Daily, and validate when you are ready. You do not need to open Obsidian.

It opens and edits a local Examined Human SQLite database in a folder you choose in Files, on this iPhone or in iCloud Drive (your Obsidian vault in iCloud Drive works). It has no accounts, server, sync client, ads or telemetry. The app's pages run offline. Only the optional typing coach goes online, and nothing does until you add an API key for it in **Settings → Coach**. iOS asks for notification permission only if you switch on nudges. The app runs on iPhone only, not on iPad or Mac.

## What it does (0.2.5)

Everything in the [Android app's 0.2.5 notes](../android/README.md):

- **Daily Assessment** is the home screen, with drafts, **Validate Day**, **Import Daily Form**, the phone **Calendar**, the dashboards, **Custom dashboards** and the Command Center.
- **Practice** (Streaks and guides) with your coach: **Marcus Aurelius**, **Seneca**, **Epictetus** or **Porcia Catonis**.
- **The typing coach.** Type what you did and it goes into the day's draft, with **Undo**. Add your provider's API key in **Settings → Coach**. iOS shows its own secure field for it; the key stays in this iPhone's keychain (this device only, readable only while it is unlocked) and is sent only to that provider's address. The app's pages never see it.
- **Widgets.** **Coach** (small, medium and large), **Streak board** (medium and large) and **Quick log** (small and medium on the Home Screen, round or rectangular on the Lock Screen). They refresh at midnight and whenever the app saves.
- **Quick capture.** Tap **Quick log**, touch and hold the app icon and choose **Log with coach**, say "Log with Examined Human" to Siri, or share text from another app to **Examined Human**. Shared text waits in the coach's message box until you send it.
- **Nudges**, off until you switch them on in **Practice → Nudges**, with the Android app's rules: the evening guard speaks only when a streak you chose is at risk, at most one nudge a day (two if you allow it), none in quiet hours, and three unanswered nudges pause them until you resume. **Not now** on a nudge answers it without opening the app.
- **Settings** as on Android, including **Birthday (optional)** for the 100-year weekly heatmaps.
- **Privacy**, all off by default in **Settings → Privacy and notifications**: **App lock** (Face ID or your passcode), **Hide from screen recording** (covers the app while the screen is recorded or mirrored, and in the app switcher) and hiding commitment names in widgets and nudges.

### Differences from Android

- iOS does not let an app block screenshots. **Hide from screen recording** covers the app while the screen is recorded or mirrored instead.
- iOS does not wake apps when a nudge is due, so the app plans the coming week's nudges each time it runs and re-reads your database in the background when iOS allows. A day you validated on another device can still get one nudge if the app has not had that chance.
- Sharing to the app does not open it. Open the app when you are ready; the text is waiting.
- Choose a folder **On My iPhone** or in **iCloud Drive**. Folders from other storage apps are refused, because they cannot promise the safe, never-replace saves the app relies on.

## Install on your iPhone

The **iOS** workflow on GitHub builds an unsigned app for iPhone. Apple runs only signed apps, so you sign it with your own Apple ID when you install it:

1. On GitHub, open your fork's **Actions → iOS**, select the latest green run and download **ExaminedHuman-iphone-unsigned-ipa**. Unzip it to get `ExaminedHuman-0.2.5-unsigned.ipa`.
2. Install it with a sideloading tool that signs with your Apple ID, for example Sideloadly (Windows or Mac) or AltStore.
3. On the iPhone, trust your Apple ID in **Settings → General → VPN & Device Management**, and switch on **Settings → Privacy & Security → Developer Mode** if iOS asks.

A free Apple ID signs an app for 7 days; your tool can re-sign it before then. The widgets and the Share extension each need an app ID of their own. If your tool reports that you have reached a limit, let it remove the app extensions: the app keeps working, without widgets and the Share sheet. A paid Apple Developer account has neither limit. Sideloading tools may rename the shared App Group for your account; the app reads the group from its own signature, so widgets keep working.

To update, install the new build over the old one with the same Apple ID. Your records stay in your folder either way; the app's own settings (folder, coach, nudges and keys) stay only if you install over it.

## Safe trial with existing records

Try it on a copy first. Put a copy of your database in a new folder in Files, choose that folder, and compare the results with Obsidian before you choose your real vault. The app saves each change to a new file, checks it, and only then swaps it in; it never overwrites your database in place. Whole-form validation makes the same verified Daily backup as the plugin.

## Development

The app needs a Mac with Xcode 16 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen), or GitHub: every push to the `ios-app` branch runs [.github/workflows/ios.yml](../.github/workflows/ios.yml) on a macOS runner, which builds the app, runs the tests on an iPhone simulator, keeps screenshots and packs the `.ipa`.

From the repository root with Node 22+:

```bash
npm ci
node ios/web-build.mjs
cd ios && xcodegen generate && open ExaminedHuman.xcodeproj
```

`web-build.mjs` builds the shared mobile page (`android/web`) for iOS into `ios/build/web` and the coach lines and drawings into `ios/build/shared`. To run the app on your own iPhone from Xcode, choose your team for the **ExaminedHuman**, **Widgets** and **Share** targets.

`node android/tools/demo-database.mjs ios/build/demo/EH.db` writes a synthetic database. The UI tests open it when `TEST_RUNNER_EH_TEST_DATABASE` holds its full path:

```bash
TEST_RUNNER_EH_TEST_DATABASE="$PWD/ios/build/demo/EH.db" xcodebuild test -project ios/ExaminedHuman.xcodeproj \
  -scheme ExaminedHuman -destination 'platform=iOS Simulator,name=iPhone 16'
```

These checks run without a Mac. Set `EH_PLAYWRIGHT` and `EH_CHROMIUM` as for the Android smoke test, then:

- `EH_PLATFORM=ios node android/smoke.mjs` runs the page with iOS wording through the same offline smoke test as Android.
- `node ios/tools/check-art.mjs` checks that the coach drawings the widgets and notifications use match the page's.
- `node ios/tools/app-icon.mjs` redraws the app icon.

### How it is built

| Path | What it does |
| --- | --- |
| `App/Web/` | One `WKWebView` shows the page from `eh-app://localhost/`, served from the app bundle. Content rules block `http`, `https`, `ws` and `ftp`, and only the page itself may load, so the page stays offline. `Bridge.swift` answers the same host actions as Android's `MainActivity` (folders, opening, verified saves, notes, the coach). |
| `App/Storage/` | `DatabaseFiles.swift` is a line-for-line port of `android/java/DatabaseFiles.java`: same guards, backups, retention and messages. `LocalFolder.swift` coordinates every file operation with Files and iCloud, creates only exact new names and never replaces a file. |
| `App/Coach/` | Coach settings, planned nudges with a background refresh, the read-only streak check (`DbProbe`), provider requests and the keychain (`CoachAgent`, `KeyStore`), and launch routes from widgets, nudges, the quick action, Siri and sharing. |
| `Shared/` | The App Group store and the coach's lines, streak rules and drawings, used by the app and the widgets. |
| `Widgets/`, `Share/` | The WidgetKit and Share extensions. |
| `Tests/`, `UITests/` | Unit tests port Android's storage tests and check coach lines, streaks and nudge plans against values from the page's own code. UI tests open the demo database and take screenshots. |

The bundle identifier is `org.examinedhuman.app` and the App Group is `group.org.examinedhuman.app`. Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` for new versions.
