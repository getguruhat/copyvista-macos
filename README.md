# CopyVista

**Capture it. Mark it up. Find it later.**

**[Download for Mac](https://github.com/getguruhat/copyvista-macos/releases/latest)** · [Website](https://guruhat.com/apps/copyvista/?ref=github) · [Windows version](https://github.com/getguruhat/copyvista-windows)

![CopyVista menu panel](docs/menu.png)

CopyVista is a native macOS screenshot tool from GuruHat. Press **⌘⇧2**, drag over anything, draw on it, then copy or save. When you save, Apple's on-device models read the screenshot and give the file a descriptive name and a category folder, such as `Documents/Acme invoice 4821 total due.png`.

Built with Swift, SwiftUI and AppKit. No accounts, cloud service, analytics, or runtime dependencies. Capture, naming and text reading happen on your Mac.

![Marking up a capture](docs/capture.png)

## Requirements

- macOS 14 or later on Apple silicon.
- AI file naming needs macOS 26 or later with Apple Intelligence turned on. Without it CopyVista still names files from the text on screen.

## Install

1. [Download the DMG](https://github.com/getguruhat/copyvista-macos/releases/latest), open it and drag CopyVista to Applications.
2. CopyVista isn't notarized by Apple, so macOS blocks it the first time. Open **System Settings → Privacy & Security** and click **Open Anyway**.

## Features

- Lightshot-style capture: drag to select, then move or resize the selection with its handles.
- Rectangle, ellipse, arrow, line, pen, highlighter and text tools, eight colours and stroke sizes. Hold **Shift** for squares, circles and 45° lines.
- **Pixelate** hides passwords, keys or faces.
- **Aspect ratios** (1:1, 4:5, 3:4, 9:16, 16:9) lock the shape of the selection.
- **Magnifier** zooms in on a detail: drag over it and a rounded, framed zoomed copy appears, with a 1.5x to 6x stepper next to the tools.
- **Your toolbar, your way:** Settings → Toolbar has a checkmark for every tool and action, so the capture toolbar only shows what you use.
- **Cut out** removes the background around the main subject in your selection (Apple's on-device Vision "lift subject" model), so you can copy or save it as a transparent PNG. Click it again, or press ⌘Z, to put the background back.
- **Copy** to the clipboard or **Save** to disk. ⌘C, ⌘S, ⌘Z and Esc work too.
- Files are named from what's in the screenshot using Vision (text and object recognition) and the Apple Intelligence on-device model. Without Apple Intelligence it falls back to the biggest text on screen plus the app name.
- Optional category folders (Code, Web, Chat, Documents, …) inside the save folder.
- Menu-bar panel with recent screenshots, a Settings and About window, light, dark or system appearance, and launch at login.
- **Update check:** CopyVista asks GitHub for the latest release a minute after launch and then once a day, and offers the download. It never installs anything by itself.

## Use

1. Press **⌘⇧2**, or click the menu-bar icon and choose **Capture Area**.
2. Allow **Screen Recording** the first time, then quit and reopen CopyVista.
3. Drag over an area, mark it up, and click **Save** or **Copy**.

Screenshots go to `~/Pictures/CopyVista` by default. Change the folder in Settings.

## Use from Claude Code or Codex (MCP)

CopyVista is also an MCP server, so an AI tool can find and look at your screenshots. **"Let AI tools see my screenshots" is on by default** (turn it off in Settings any time), and so is AI file naming. An AI tool still has to be connected once: in Settings, use **Copy for Claude Code** (or **Copy for Codex**) and paste the command in Terminal. It looks like:

```sh
claude mcp add --scope user copyvista -- /Applications/CopyVista.app/Contents/MacOS/CopyVista --mcp
```

| Tool | What it does |
| --- | --- |
| `search_screenshots` | Find screenshots by words in their name, folder, app, recognised objects or the text read from the image. An empty query lists the newest. Filters: `app`, `category`, `days`, `limit`. |
| `get_screenshot` | One screenshot's details, its text and the image (scaled to at most 1568 px). |
| `latest_screenshot` | The newest screenshot, for "my last screenshot". |
| `list_windows` | The windows open on your Mac by app, with size and visibility. Titles only show for apps you allowed. |
| `capture_window` | A clean screenshot of one app's window: no desktop, menu bar, Dock or cursor, transparent rounded corners, no shadow unless asked. Options: `app`, `title`, `window_id`, `shadow`, `scale`, `background` (transparent, white, black or a hex colour), `padding`, `name`, `bring_to_front`, plus the documentation options below. Saves a PNG in `App windows/` and returns its path and the image. |
| `list_presets`, `save_preset`, `delete_preset` | Saved looks for window captures. See **For documentation** below. |
| `request_screenshot` | Opens CopyVista so **you** pick an area and press Save or Copy, then returns it. You can cancel. |

Try: "find the screenshot of the invoice from last week", "look at my last screenshot and tell me what the error means", or "I'll show you the problem" (the AI calls `request_screenshot`).

Window capture has its own switch, **Let AI tools capture app windows**, also on by default. Each app still asks first (Allow once, Always allow, or Deny), and "Always allowed" apps are listed in Settings → AI Tools so you can remove them. Try: "take a clean screenshot of the Safari window for the pricing page of the website."

### For documentation

`capture_window` has options that make a set of screenshots consistent and safe to publish:

- **`preset`** applies a saved look (background, padding, shadow, scale, redaction) so every image matches. `docs-light` and `docs-dark` are built in; `save_preset` adds your own (stored in `~/Library/Application Support/CopyVista/presets.json`). Anything passed explicitly overrides the preset.
- **`redact`** paints solid black boxes over sensitive text *before* the PNG is saved or indexed: `true` covers emails, secrets (API keys, tokens, JWTs, private keys, `password=` lines) and card numbers (Luhn-checked); or pass a list of `email`, `secrets`, `cards`, `phone`, or `all`. **`redact_text`** adds exact strings, such as a name or host. It reads the result again and reports `redaction_remaining`, which should be 0. Matching happens on the text Vision can read, so treat it as a strong safety net, not a guarantee: look at the image before publishing.
- **`include_menus`** also captures the app's open menus, popovers and tooltips that overlap the window. Open the menu first. It closes if the app loses focus, so choose **Always allow** for that app beforehand (the permission question would close it), and don't combine it with `bring_to_front`. **`delay`** (0 to 10 seconds) waits before capturing so a hover tooltip can appear. The result reports `windows_in_picture`, so a missed menu is easy to spot.

Try: "retake every screenshot in the docs with the docs-light preset and redact anything private."

What it can and can't do:

- It only sees screenshots CopyVista saved, or PNGs in the save folder, by id. It cannot read other files and it never captures by itself.
- Text is read on your Mac with Apple's Vision framework and kept in `~/Library/Application Support/CopyVista/index.json`. Nothing is uploaded by CopyVista. Whatever an AI tool reads is sent to that tool's provider like any other message, so keep it off if you screenshot secrets.
- Screenshots already in your save folder are read the first time an AI tool searches (up to 25 per search).

## Build

```sh
./build-app.sh            # CopyVista.app and CopyVista-1.0.1-Installer.dmg
./build-app.sh --install  # also copies to /Applications
```

The app is ad-hoc signed, so macOS may ask for Screen Recording again after a rebuild. Set `CODESIGN_IDENTITY` to a stable signing identity to avoid that.

Handy checks that need no permissions:

```sh
CopyVista.app/Contents/MacOS/CopyVista --selftest out.png   # annotation drawing and AI naming
CopyVista.app/Contents/MacOS/CopyVista --selftest-redact out.png   # redaction and preset merging
CopyVista.app/Contents/MacOS/CopyVista --selftest-pixelate outdir   # pixelated text stays out of names and search
CopyVista.app/Contents/MacOS/CopyVista --render /tmp/shots  # renders the panel, Settings and overlay to PNGs
```

`make-icon.swift` redraws the app icon.

MIT licensed.
