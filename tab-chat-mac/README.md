# Tab Chat for macOS

The Tab Chat Chrome extension as a macOS menu bar app. The plan is in [`../tab-chat/docs/MACOS_PLAN.md`](../tab-chat/docs/MACOS_PLAN.md).

**Status: Phase 3.** Same UI, settings and chat. Reads the screen of the app you're using (📄 Read page,
Auto-answer, the welcome suggestions). Screenshots: 📷 Screenshot, ⌥⇧S region capture, and pasted images.
Phase 4 (OCR fallback, first-run permission screen) is next.

## Build and run

Needs macOS 14+ on Apple Silicon and the Xcode Command Line Tools. Xcode itself is not needed.

```
./build.sh
open "build/Tab Chat.app"
```

`build.sh` compiles the Swift files with `swiftc`, copies `panel.html`, `panel.css` and `panel.js` from `../tab-chat`, and signs the app ad-hoc.
Change those web files once and both the extension and the app get the change.

## Use

- The chat bubbles icon in the menu bar opens and closes the window. Right click it to quit.
- The window floats over all apps, on every Space, and over full-screen apps.
- Drag the dark bar to move it. Drag an edge to resize. **–** collapses it to the bar. **×** closes it.
- Closing the window ends the conversation, like the extension.
- The app you were using stays the active app while you type in Tab Chat.

## Reading the screen

- Tab Chat reads the **focused window of the last app you used** (not Tab Chat itself). The header shows it as "Window title — App".
- It uses the macOS Accessibility API, so it needs **Accessibility permission**. The first read asks for it. Turn it on in System Settings → Privacy & Security → Accessibility, then ask again.
- Only text inside the window and inside the visible part of each scroll area is read. Text you have to scroll to is skipped.
- Pieces of text on the same visual line are joined, so `cleanText()` in `panel.js` (shared with the extension) can drop timer lines like "Time remaining: 0 h : 12 m : 30 s" and lines that repeat the window title.
- ARIA `role="timer"` elements are skipped.
- Chrome and Electron apps build their Accessibility tree only when asked. The first read of such an app waits 0.5 s for this.
- One read stops after 10,000 elements or 2 seconds.
- Apps with little Accessibility text (games, screen shares, image-only PDFs) need the OCR fallback from Phase 4.

**After every rebuild** you must turn on Accessibility and Screen Recording again. An ad-hoc signature changes with each build, and macOS ties the permissions to it. `build.sh` removes the old entries for you (`tccutil reset`).

## Screenshots and ⌥⇧S

- **⌥⇧S works from any app.** It opens Tab Chat if it's closed and dims the screen under the mouse.
  - **Drag** a box: that part of the screen is sent.
  - **Click**: the front window of the app you were using is sent.
  - **Esc**: cancel, nothing is sent.
- Each capture starts a fresh chat and sends right away, the same as the extension (`captureFor` → `attachAndSend` in `panel.js`).
- **📷 Screenshot** sends the front window of the app you're using with each question.
- If that app has no normal window (a dialog, a menu bar app), the whole screen under the mouse is captured.
- Tab Chat's own windows are never in a screenshot.
- Screenshots need **Screen Recording permission**. The first capture asks for it: System Settings → Privacy & Security → Screen & System Audio Recording → Tab Chat.
- ⌥⇧S is a global hot key. While the app runs, Chrome doesn't get ⌥⇧S, so the extension's shortcut won't fire. Quit the app, or change the extension's shortcut at `chrome://extensions/shortcuts`.

## Hide from screen sharing

- Open ⚙ Settings → **🙈 Hide from screen sharing**. It works right away, with no Save. It is off by default and saved between launches (storage key `hideFromSharing`).
- The switch exists only in the Mac app. `chrome-shim.js` adds it to the Settings panel, so the shared `panel.html` is unchanged.
- When on, the panel sets `sharingType = .none`, so macOS leaves it out of screenshots, recordings and screen shares.
- **Not reliable on macOS 15+.** Apps that capture with ScreenCaptureKit may still show the panel. Test it with your meeting app before you rely on it.

## Where things are saved

| What | Where |
|---|---|
| API key | Keychain, service `dev.keder.tabchat` |
| Model and switches | `UserDefaults` of `dev.keder.tabchat` |

After each rebuild, macOS asks once for your login password to let Tab Chat read the saved key. This is because an ad-hoc signed app gets a new signature every build. Click **Always Allow**. Keychain calls run off the main thread, so the app doesn't freeze while the prompt is open.

## Files

| File | What it does |
|---|---|
| `TabChat/AppDelegate.swift` | Menu bar icon, floating panel, dark title bar, Edit menu shortcuts |
| `TabChat/Bridge.swift` | Serves the web files at `tabchat://app/`. Answers `chrome.*` calls: storage, Keychain, clipboard, current "tab", screen read |
| `TabChat/Capture.swift` | Global ⌥⇧S, the drag-to-select overlay, ScreenCaptureKit screenshots |
| `TabChat/ScreenReader.swift` | Tracks the target app. Reads its focused window with Accessibility and joins the text into visual lines |
| `TabChat/chrome-shim.js` | Fake `chrome.*` for `panel.js`, injected before the page loads |
| `TabChat/SelfTest.swift` | Self-check, see below |
| `TabChat/Info.plist` | Bundle id, version 0.4.0, menu bar only (`LSUIElement`) |

## Self-check

```
TABCHAT_SELFTEST=1 "build/Tab Chat.app/Contents/MacOS/TabChat"
```

It loads the panel, then checks storage, Keychain, clipboard, and that both APIs answer the page (a fake key gives `401`, which proves CORS is fine). It also checks the line joining, `cleanText()`, the current "tab", one real read and one real capture of the app in front, the ⌥⇧S registration, the crop math, and the Hide from screen sharing switch. It uses its own Keychain entry, so it never reads your saved key and never causes a password prompt. It prints JSON and quits.

Expected, with both permissions on (without them, `read` and `capture` are errors that ask for the permission):
```
{"swiftLines":"ok","hotkey":true,"keychain":"ok"}
{"hiddenFromSharing":true}
{"ui":true,"storageGet":{"selftest":true,"selftestText":"x"},"storageRemoved":{},"anthropic":401,"openrouter":401,"offscreenCanvas":true,"cleanText":"ok","tab":{"title":"…","active":true,"idIsNumber":true},"read":"ok, N chars","otherScript":"rejected: Not available in the Mac app.","crop":"200x100","capture":"ok, data:image/jpeg;base64,","hideSwitch":true,"jsErrors":[]}
{"clipboard":"tabchat-selftest"}
```

## Debug

The web view is inspectable. In Safari, turn on Settings → Advanced → "Show features for web developers". Then open Develop → (this Mac) → Tab Chat.
