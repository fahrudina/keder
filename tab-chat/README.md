# Tab Chat

A Chrome extension that lets you ask an AI about whatever is on your screen. Open the side panel, type a question, and Tab Chat sends the text currently visible in your tab to the AI along with your question.

It works with an **OpenRouter** key (any model on OpenRouter) or an **Anthropic** key (Claude directly).

## Features

- **Floating window**: opens on top of the page, so the web app keeps its full width. Drag it, resize it from the corner, minimize or close it.
- **Reads only what you see**: text in the visible part of the tab, including embedded frames and web components, plus typed form values, selected options and image descriptions. Off-screen, hidden, transparent and covered text, scripts and styles are left out. Invisible anti-copy overlays don't block it.
- **Follows you**: every question re-reads the screen, so you can scroll or switch tabs and just ask again.
- **One-tap suggestions**: summarize, explain simply, translate, answer the question on screen with or without an explanation.
- **📷 Screenshot**: also sends a picture of the screen, so the AI can read photos, handwriting, charts, PDFs and canvas apps like Google Docs. Turns on by itself when a page has almost no readable text.
- **Auto-answer**: turn it on and Tab Chat watches the screen. When a new question appears (for example, you move to the next quiz question), it answers automatically.
- **⚡ Quick answer**: answers without explanation and with as little model thinking as the model allows. Faster and cheaper.
- **Formatted replies**: bold, lists, headings and code, with a Copy button.
- **Light and dark mode**: follows your system setting.

## Install (developer mode)

1. Open `chrome://extensions`.
2. Turn on **Developer mode** (top right).
3. Click **Load unpacked** and choose the `tab-chat` folder.
4. Pin the extension and click its icon. A floating Tab Chat window opens on the page. Click the icon again to close it.

After changing any file, click the reload icon on the Tab Chat card in `chrome://extensions`.

## Setup

The first time you open the panel, settings open automatically.

1. Paste your API key:
   - OpenRouter: starts with `sk-or-`. Get one at https://openrouter.ai/keys.
   - Anthropic: starts with `sk-ant-`. Get one at https://console.anthropic.com.
2. Optionally enter a model ID. Leave it empty for the default:
   - OpenRouter: `anthropic/claude-opus-5.5`. Other IDs are listed at https://openrouter.ai/models.
   - Anthropic: `claude-opus-5-5`.
3. Click **Save**.

Change these later with the **⚙** button. Leaving the key field empty when you save keeps your current key.

## Usage

| Action | How |
|---|---|
| Move the window | Drag its dark title bar |
| Resize the window | Drag its bottom-right corner |
| Minimize / close | **–** / **×** in the title bar, or click the toolbar icon again |
| Ask a question | Type in the box and press **Enter** (Shift+Enter for a new line) |
| Use a suggestion | Click one of the suggestions on the welcome screen |
| Start over | Click **+** in the header |
| Copy an answer | Click **Copy** under the answer |
| Retry after an error | Click **Try again** |

### Auto-answer

Turn on the **Auto-answer** switch above the text box. Tab Chat answers the question on screen right away, then checks the screen every 2 seconds. When a different question appears and the page has settled, it answers that one too, using the ⚡ quick-answer prompt.

- Countdown timers ("Time remaining: 0 h : 12 m : 30 s") and the page title are left out of the page text, and question numbers are ignored. Clicking an answer option usually is too, unless the page shows new text after you click.
- On screens without a question, nothing is shown.
- Each new question costs one request and starts fresh: earlier questions aren't sent again, which keeps cost low. Turn it off when you're done.
- It stops when you close the panel or switch it off.

### 📄 Read page

Off by default: your question (and any screenshot) is all that's sent, so nothing from the tab is read when you open Tab Chat or ask. Turn it on to send the text visible in the tab with every question. The suggestions on the welcome screen and Auto-answer always read the page, since they're about what's on screen. The setting is remembered.

### 💡 Clue only

Turn on **💡 Clue only** (next to Auto-answer) when you want to work questions out yourself. Every reply then explains what the question asks and the idea behind it, and gives a clue or two, but not the answer. This covers typed questions, the suggestions, and Auto-answer. The setting is remembered.

### Attach a screenshot

Screenshots are **sent right away, in a new chat** (the previous conversation is cleared). If you've typed something in the box, that's the question; otherwise Tab Chat answers the question in the screenshot (a clue only, when 💡 Clue only is on).

- **⌥⇧S** (Alt+Shift+S), then **drag a box** over the part of the page you want. When you let go it's sent. Click instead of dragging to send the whole screen; Esc cancels. Change the key at `chrome://extensions/shortcuts`. Tab Chat must be open on that tab.
- **Paste** an image into the text box to send it. For part of the screen, use your system's copy-to-clipboard screenshot (⌘⌃⇧4 on Mac, Win+Shift+S on Windows), then ⌘V / Ctrl+V.
- If a reply is still running, the screenshot waits above the box until you send. Click **×** to remove it.

### 📷 Screenshot

Turn on **📷 Screenshot** (next to Auto-answer) to send a picture of the visible tab with each question. A small preview appears in your message. Use it for:
- photos and scans (for example, a photo of a handwritten ledger in WhatsApp);
- PDFs opened in Chrome;
- charts, diagrams and canvas apps (Google Docs and Sheets, Figma).

Your choice is remembered. Even when it's off, a screenshot is sent automatically if the page has almost no readable text (under 40 characters), which covers PDFs and image-only pages.

- The floating window hides itself for a split second while the screenshot is taken.
- Each screenshot adds roughly 1,500–3,000 tokens, and earlier screenshots in the same conversation are sent again with each new question. Click **+** to start fresh.
- The model must be able to see images. The default Claude models can; some OpenRouter models can't.
- The screenshot only works while the tab is the one showing in its window.
- Auto-answer still detects new questions from text only, so it won't trigger on image-only questions or PDFs.

### Quick answer vs. explained answer

| | ⚡ Without explanation | Explain why |
|---|---|---|
| Speed | Faster | Slower |
| Cost | Fewer output tokens, less thinking | More |
| Accuracy | Same on simple questions; can drop on questions that need reasoning or calculation | Best |

Some models can't skip thinking (Claude Opus 5.5 and Sonnet 5.5 on OpenRouter). For those, ⚡ uses the lowest thinking level instead. For the fastest quick answers, set the model to `anthropic/claude-haiku-5.5`.

### Floating window vs. side panel

The floating window belongs to the tab you opened it on. It keeps reading that tab even if you switch to another one, and it closes when that page reloads or navigates away. One-page apps like WhatsApp Web keep it open. On pages where extensions can't add anything (`chrome://` pages, the Chrome Web Store), the icon opens the side panel instead.

Because the floating window is added to the page, the site's own scripts can notice it. The side panel can't be seen by the page, but it does make the page narrower.

## Privacy

- Your API key is stored in this browser's extension storage (`chrome.storage.local`), unencrypted. It is only sent to the provider you chose.
- Page text, and screenshots when used, are read only when you ask a question, and are sent only to OpenRouter or Anthropic. A screenshot shows everything visible in the tab, including anything private on screen.
- Nothing is sent anywhere else, and there are no analytics.

## Limitations

- Chrome doesn't allow extensions to read `chrome://` pages, the Chrome Web Store, or the new tab page.
- Without 📷 Screenshot, text inside images and photos, canvas apps, and videos isn't read. Only image descriptions (`alt` text) are. PDFs and image-only pages get a screenshot automatically.
- Replies arrive all at once, not word by word.
- Tables and links in replies are shown as plain text.
- The conversation is lost when the panel is closed.

## Technical documentation

See [docs/TECHNICAL.md](docs/TECHNICAL.md).
