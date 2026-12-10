# Tab Chat for macOS

The Tab Chat Chrome extension as a macOS menu bar app. The plan is in [`../tab-chat/docs/MACOS_PLAN.md`](../tab-chat/docs/MACOS_PLAN.md).

**Status: Phase 1.** Same UI, settings, and chat with OpenRouter or Anthropic.
Reading the screen (Phase 2) and screenshots / ⌥⇧S (Phase 3) are not built yet.
Until then, 📄 Read page, 📷 Screenshot, Auto-answer and the welcome suggestions show "I can't read this tab".
Typed questions and pasted images work.

## Build and run

Needs macOS 13+ on Apple Silicon and the Xcode Command Line Tools. Xcode itself is not needed.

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

## Where things are saved

| What | Where |
|---|---|
| API key | Keychain, service `dev.keder.tabchat` |
| Model and switches | `UserDefaults` of `dev.keder.tabchat` |

After each rebuild, macOS may ask once for the Keychain password. This is because an ad-hoc signed app gets a new signature every build. Click **Always Allow**.

## Files

| File | What it does |
|---|---|
| `TabChat/AppDelegate.swift` | Menu bar icon, floating panel, dark title bar, Edit menu shortcuts |
| `TabChat/Bridge.swift` | Serves the web files at `tabchat://app/`. Answers `chrome.*` calls: storage, Keychain, clipboard |
| `TabChat/chrome-shim.js` | Fake `chrome.*` for `panel.js`, injected before the page loads |
| `TabChat/SelfTest.swift` | Self-check, see below |
| `TabChat/Info.plist` | Bundle id, version 0.4.0, menu bar only (`LSUIElement`) |

## Self-check

```
TABCHAT_SELFTEST=1 "build/Tab Chat.app/Contents/MacOS/TabChat"
```

It loads the panel, then checks storage, Keychain, clipboard, and that both APIs answer the page (a fake key gives `401`, which proves CORS is fine). It prints JSON and quits. It does not touch a saved API key.

Expected:
```
{"ui":true,"storageGet":{"selftest":true,"selftestText":"x"},"storageRemoved":{},"keychain":"ok","anthropic":401,"openrouter":401,"offscreenCanvas":true,"jsErrors":[]}
{"clipboard":"tabchat-selftest"}
```

## Debug

The web view is inspectable. In Safari, turn on Settings → Advanced → "Show features for web developers". Then open Develop → (this Mac) → Tab Chat.
