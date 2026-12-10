# Plan: Tab Chat as a macOS app

## Goal

A macOS app with the same UI/UX and the same features as the Tab Chat Chrome extension (v0.4.0).
The app works on top of any app, not only Chrome.

## Main idea: reuse the web UI

The app is a small Swift shell around a `WKWebView`.
The web view loads the same `panel.html`, `panel.css` and `panel.js`.
So the UI is the same by construction. We do not redraw it in SwiftUI.

`panel.js` calls `chrome.*` APIs. The app adds one file, `chrome-shim.js`.
It defines a fake `chrome` object. Each call goes to Swift through `window.webkit.messageHandlers`.
`panel.js` stays almost unchanged. Both products share one copy of the web files.

### Why Swift + WKWebView, not Electron or Tauri

| Option | What it means | Example |
|---|---|---|
| Swift + WKWebView (chosen) | Native shell, system web view | App size ~2 MB. Full access to Accessibility, ScreenCaptureKit, global hotkeys. |
| Electron | Bundles Chromium + Node | App size ~200 MB. Still needs native code for Accessibility text reading. |
| Tauri | Rust shell, system web view | Same web view as Swift, but adds Rust and a build toolchain for no gain here. |

## Chrome API → macOS mapping

| Extension feature | Chrome API today | macOS replacement |
|---|---|---|
| Floating window, drag, resize, – and × | `toggleOverlay()` injects a shadow-root div + iframe into the page | `NSPanel`, level `.floating`, style `.nonactivatingPanel`, `.resizable`. Stays on top of all apps and all Spaces. The quiz app stays the frontmost app. |
| Toolbar icon opens/closes the window | `chrome.action.onClicked` in `sw.js` | Menu bar icon (`NSStatusItem`). Click toggles the panel. |
| Side panel fallback | `chrome.sidePanel` | Not needed. The panel works over every app. Drop it. |
| Read page text (📄 Read page, Auto-answer, suggestions) | `chrome.scripting.executeScript(visibleText, allFrames)` | Accessibility API (`AXUIElement`) on the focused window of the target app. Walk the tree, collect `AXValue` / `AXTitle` / `AXDescription` text that is on screen. Return lines to JS. Fallback: Vision OCR (`VNRecognizeTextRequest`) on a screenshot, for apps with poor Accessibility (some Electron apps, games, PDFs as images). |
| Timer, title and URL filters | Inside `visibleText()` (DOM walk) and `systemPrompt()` | Keep the line filters (`isTimerLine`, `isTitle`, URL regex) in JS. Move them out of `visibleText()` into a shared function so both products use them on plain lines. `role="timer"` maps to AX role checks where the app exposes it. |
| Target "tab" | `boundTabId`, `chrome.tabs.get/query` | Target = last frontmost app that is not Tab Chat (`NSWorkspace.didActivateApplicationNotification`). Its focused window is "the tab". |
| Header title | `tab.title`, `chrome.tabs.onActivated/onUpdated` | Focused window title via AX (`kAXTitleAttribute`), plus app name. Update on app switch and `kAXTitleChangedNotification`. Not sent to the model, same as today. |
| 📷 Screenshot switch | `chrome.tabs.captureVisibleTab` | ScreenCaptureKit (`SCScreenshotManager.captureImage`) of the target window. Our panel is excluded by the capture filter, so no hide/show step. |
| ⌥⇧S region capture → send to fresh chat | `chrome.commands` + `selectRegion()` injected into the page | Global hotkey (Carbon `RegisterEventHotKey`, no permission needed). Shows a full-screen transparent `NSWindow` with the same dim + crosshair + drag box. Click = whole target window, drag = region, Esc = cancel. Capture with ScreenCaptureKit, crop, send as JPEG data URL to JS, then the existing `attachAndSend()` runs. Works across the whole screen, not only one tab. |
| Paste an image | `paste` event in `panel.js` | Same code. Works in WKWebView. |
| Settings (API key, model, switches) | `chrome.storage.local` | Shim → `UserDefaults`. The API key goes to the Keychain. |
| API calls (OpenRouter, Anthropic) | `fetch` from extension page | Same `fetch` from WKWebView. Anthropic already sends `anthropic-dangerous-direct-browser-access`. If CORS fails for the `file://` origin, load the UI from a custom scheme (`WKURLSchemeHandler`, e.g. `tabchat://app/panel.html`), or proxy `fetch` through `URLSession`. |
| Auto-answer (poll every 2 s) | `setInterval` + `readTab` | Same JS. Each poll asks Swift for AX text. AX reads are fast (~10–50 ms). |

## macOS permissions

| Permission | Why | Example prompt |
|---|---|---|
| Accessibility | Read text from other apps | System Settings → Privacy & Security → Accessibility → Tab Chat |
| Screen Recording | Screenshots and region capture | System Settings → Privacy & Security → Screen & System Audio Recording |

The app shows a short setup screen on first run with a button for each permission.
The app must **not** be sandboxed, because AX reading of other apps does not work in App Sandbox.
So it cannot ship on the Mac App Store. Ship it as a signed + notarized `.dmg` (needs an Apple Developer account, $99/year). For personal use, an unsigned local build is fine.

## Project layout

```
keder/
├── tab-chat/                 Chrome extension (unchanged source of panel.*)
└── tab-chat-mac/
    ├── TabChat.xcodeproj
    ├── TabChat/
    │   ├── AppDelegate.swift       Menu bar icon, NSPanel, hotkey
    │   ├── Bridge.swift            WKScriptMessageHandler: shim calls → Swift
    │   ├── ScreenReader.swift      AX text walk + Vision OCR fallback
    │   ├── Capture.swift           ScreenCaptureKit + region overlay window
    │   └── chrome-shim.js          Fake chrome.* on top of webkit.messageHandlers
    └── (build phase copies ../tab-chat/panel.{html,css,js} into the app bundle)
```

## Phases

Each phase ends with a check you can see.

### Phase 1: Shell with the same UI
- Xcode app, macOS 13+ (needed for ScreenCaptureKit screenshot API).
- `NSPanel` floating window with `WKWebView` loading `panel.html`.
- Menu bar icon toggles it.
- `chrome-shim.js` with `chrome.storage.local` only. Other calls return empty results.

Check: the panel opens over any app and looks the same as the extension. Settings save and survive a restart. A typed question gets an answer from OpenRouter and from Anthropic.

### Phase 2: Read the screen
- Track the target app (last frontmost app that is not Tab Chat).
- `ScreenReader.swift`: AX walk of the focused window → lines.
- Move the timer/title/URL filters into one shared JS function used on lines.
- Shim: `chrome.scripting.executeScript({ func: visibleText })` → Swift AX text. `chrome.tabs.get/query` → target window title. `onActivated/onUpdated` → app switch / title change events.

Check: with 📄 Read page on, a question about a quiz page in Chrome and Safari gets a correct answer. "Time remaining: 0 h : 12 m : 30 s" is not in the text sent to the model. Header shows the window title.

### Phase 3: Screenshots and ⌥⇧S
- ScreenCaptureKit capture of the target window (📷 switch).
- Global hotkey ⌥⇧S, region overlay window, crop, then `attachAndSend()` in JS (fresh chat, auto send).

Check: ⌥⇧S over a quiz in any app, drag a box → a new chat starts and the answer arrives with no other action. Click = whole window. Esc = nothing sent.

### Phase 4: Auto-answer, Clue only, polish
- Auto-answer polling uses the AX reader. Confirm the timer filter keeps it from firing every second.
- 💡 Clue only and all suggestions work unchanged (pure JS).
- First-run permission screen.
- Light/dark theme follows macOS (CSS `prefers-color-scheme` already works in WKWebView).
- OCR fallback when AX returns almost no text.

Check: run the extension README feature list end to end in the app. Every item works or has a noted reason.

### Phase 5: Package
- App icon, version 0.4.0 to match the extension.
- Signed + notarized `.dmg`, or a local unsigned build.
- `README.md` for the app.

## Differences that stay

| Difference | What it means | Example |
|---|---|---|
| Text source | AX text is not the DOM. Hidden-element and "covered by another layer" checks from `visibleText()` become "on-screen frame" checks. | A modal dialog in Chrome: AX may still report text behind it. |
| Apps with poor AX | Some apps expose little or no text. OCR fallback covers them, with less accuracy. | A Zoom shared screen, a game, an image-only PDF. |
| Page URL | Not available for most apps. It was not sent to the model anyway. | — |
| Floating window on page navigation | The extension window closed on a full page load. The app panel stays open. | This is a small improvement, not a break. |

## Open questions

1. Is the app only for you, or for other people too? Only you → skip signing and notarizing.
2. Should the menu bar icon be the only entry, or do you also want a Dock icon?
3. Keep one shared copy of `panel.*` for both products (recommended), or fork them?
