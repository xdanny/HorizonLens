<div align="center">

# HorizonLens

**Your next meeting, floating quietly on Liquid Glass.**

A native macOS meeting companion that blends into your MacBook notch at rest, blooms into a calm Liquid Glass Island when you hover or click, and gets you into calls with a single tap.

[Watch the 20-second intro video](intro/horizon-lens-intro.mp4)

![HorizonLens Liquid Glass Island](intro/poster.png)

</div>

---

## Why HorizonLens

Calendar popups and cluttered menu bars pull you out of flow. HorizonLens keeps your workday visible at a glance and stays out of your way until you need it:

- **Fits every Mac display** — On notched MacBooks, the resting pill fuses seamlessly into the camera bezel with live status flanking the lens. Hover or click, and it opens into a full 360° Liquid Glass Island below. On external monitors and Studio Displays, it floats as a compact glass pill.
- **One-click join for the major meeting services** — Automatically detects links for Google Meet, Zoom, Microsoft Teams, Cisco Webex, FaceTime, Slack, Discord, Jitsi Meet, and Whereby (plus custom link patterns), opening each in its native app or your preferred browser.
- **Minimal, single-line controls** — See what is live or starting next on the left, browse your day's agenda on the right, and trigger Join, Copy Link, Snooze, New Meeting, or Settings from one clean row.
- **Gentle alerts & optional auto-join** — Get an upcoming-meeting countdown on a compact Alert Island (or optional full-screen card), snooze for 5 minutes, or let HorizonLens join automatically when a call begins.
- **Private & polite by default** — Automatically hides while you watch full-screen video or present, lets you hide meeting titles everywhere with one toggle or shortcut, and stays completely quiet when your schedule is clear.
- **Apple Calendar & Google Calendar** — Works right away with macOS Calendar, or signs directly into Google Calendar. Available in 23 languages.

---

## Getting Started

### Requirements

- **macOS 12 Monterey or later** *(macOS 26 Tahoe for native Liquid Glass; translucent vibrancy on macOS 12–15)*
- **Xcode / Swift toolchain** *(to build from source)*

### 1. Try Demo Mode First (No Permissions Needed)

Want to see how the Island feels before connecting your calendar? Launch Demo Mode with realistic sample meetings:

```bash
cd HorizonLens
./scripts/run-app.sh --demo
```

Hover over the resting notch or pill (or click the menu bar icon) to explore the expanded Island, switch meetings in the agenda, and try keyboard navigation.

### 2. Build & Install HorizonLens

Build a signed `HorizonLens.app` bundle:

```bash
cd HorizonLens
./scripts/build-app.sh
```

Then copy `HorizonLens/build/HorizonLens.app` into `/Applications` and open it.

### 3. First-Time Setup

When you launch HorizonLens normally, a short guided setup walks you through:

1. **Choose a calendar source** — Pick **macOS Calendar** (Apple Calendar, iCloud, Exchange, or any account already added to macOS) or **Google Calendar**.
2. **Pick your calendars** — Select which calendars HorizonLens should watch.
3. **Configure essentials** — Turn on upcoming-meeting notifications, optional Launch at Login, and your preferred display mode.

> **Using Google Calendar directly?** Configure a Google OAuth client ID in your app configuration before selecting Google Calendar in onboarding. If you already sync Google through macOS System Settings → Internet Accounts, simply choose **macOS Calendar** — no OAuth setup required.

---

## Everyday Controls

| Action | How |
|---|---|
| **Peek at your schedule** | Hover the resting notch or pill *(configurable delay or click-only in Settings)* |
| **Open or close the Island** | Left-click the menu bar item or click the resting pill |
| **Open the quick menu** | Right-click (or Control-click) the menu bar item |
| **Quick-join next meeting** | Hold `⌥` (Option) and click the menu bar item |
| **Browse agenda with keyboard** | `↑` / `↓` to select a meeting, `Return` to join, `Esc` to dismiss |
| **Open Settings** | Click the gear icon in the Island, press `⌘,`, or open `horizonlens://preferences` |
| **Global shortcuts** | Bind custom hotkeys in **Settings → General** for Join Next, Toggle Island, New Meeting, Clipboard Link, and Hide Titles |

---

## Customization

Open **Settings (`⌘,`)** to tailor HorizonLens to your workflow:

- **General** — Launch at Login, language override (23 languages), and global keyboard shortcuts.
- **Calendars** — Switch between macOS Calendar and Google Calendar, choose active calendars, and refresh on demand.
- **Meeting Opening** — Choose your default browser, set per-service overrides (e.g., native Zoom/Teams apps vs. Chrome/Safari), configure ad-hoc meeting creation, and manage quick bookmarks.
- **Menu Bar & Island** — Switch between Active, Built-in, or Primary display, tune hover delay or click-only mode, toggle notch fusion, full-screen courtesy, title privacy, and preview your resting pill live.
- **Notifications** — Choose between the Liquid Glass Alert Island and Full-Screen Overlay, customize reminder timing, and configure optional auto-join.
- **Advanced** — Custom meeting-link regex filters and optional AppleScript hooks when joining or starting meetings.

---

## Building & Testing

For contributors working on HorizonLens:

```bash
cd HorizonLens
swift test -Xswiftc -warnings-as-errors
```

---

## License

HorizonLens is released under the [MIT License](LICENSE).
