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

- **Fits every Mac display** — On notched MacBooks, the resting pill fuses seamlessly into the camera bezel with live status flanking the lens and opens into a 360° Liquid Glass Island on hover or click. On external and notchless displays, HorizonLens stays quietly in your menu bar and pops open the Liquid Glass Island right underneath when clicked *(with an optional always-on floating pill in Settings)*.
- **One-click join for the major meeting services** — Automatically detects links for Google Meet, Zoom, Microsoft Teams, Cisco Webex, FaceTime, Slack, Discord, Jitsi Meet, and Whereby (plus custom link patterns), opening each in its native app or your preferred browser.
- **Minimal, single-line controls** — See what is live or starting next on the left, browse your day's agenda on the right, and trigger Join, Copy Link, Snooze, New Meeting, or Settings from one clean row.
- **Gentle alerts & optional auto-join** — Get an upcoming-meeting countdown on a compact Alert Island (or optional full-screen card), snooze for 5 minutes, or let HorizonLens join automatically when a call begins.
- **Private & polite by default** — Automatically hides while you watch full-screen video or present, lets you hide meeting titles everywhere with one toggle or shortcut, and stays completely quiet when your schedule is clear.
- **Apple Calendar & Google Calendar** — Works right away with macOS Calendar, or signs directly into Google Calendar. Available in 23 languages.

---

## Install on macOS

### Requirements

- **Running HorizonLens (`.app` / `.dmg`):** **macOS 12 Monterey or later** *(native Liquid Glass on macOS 26 Tahoe; translucent vibrancy on macOS 12–15)*
- **Building from source / One-Line Installer:** **macOS 14.5 Sonoma or later** with **Swift 6.0+** *(Xcode 16+ or Command Line Tools for Xcode 16+: `xcode-select --install`)*

> **On macOS 12–14.4?** Use a prebuilt `.dmg` from [GitHub Releases](https://github.com/xdanny/HorizonLens/releases) rather than building from source, because Swift 6 requires Xcode 16+ (macOS 14.5+).

### Option 1: One-Line Clean Install *(Recommended)*

Builds an optimized release binary natively on your Mac, signs it cleanly (automatically using your local Apple signing certificate if one is in your Keychain so macOS preserves Calendar permissions across updates, or ad-hoc otherwise — pass `--ad-hoc` to force ad-hoc), installs `HorizonLens.app` to `/Applications`, registers it with macOS LaunchServices, and opens it:

```bash
curl -fsSL https://raw.githubusercontent.com/xdanny/HorizonLens/main/scripts/install.sh | bash
```

Prefer installing into `~/Applications` without administrator permissions, or want to try Demo Mode right away?

```bash
# Install to ~/Applications (no sudo)
curl -fsSL https://raw.githubusercontent.com/xdanny/HorizonLens/main/scripts/install.sh | bash -s -- --user

# Install and launch in Demo Mode (sample meetings, no calendar permissions needed)
curl -fsSL https://raw.githubusercontent.com/xdanny/HorizonLens/main/scripts/install.sh | bash -s -- --demo
```

### Option 2: Download a `.dmg` (When Published on GitHub Releases)

1. Download `HorizonLens-<version>-universal.dmg` from [GitHub Releases](https://github.com/xdanny/HorizonLens/releases).
2. Open the `.dmg` and drag **HorizonLens.app** into **Applications**.
3. Open **HorizonLens** from `/Applications` or Spotlight.

> **First open on unsigned releases:** If macOS reports that HorizonLens is from an unidentified developer, right-click **HorizonLens.app** in `/Applications` → **Open** (or allow it once under **System Settings → Privacy & Security → Open Anyway**).

### Option 3: Install or Try From a Local Clone

```bash
git clone https://github.com/xdanny/HorizonLens.git
cd HorizonLens

# Clean release install into /Applications (pass --user for ~/Applications, --no-launch to skip opening)
./scripts/install.sh
```

Want to preview the Island without installing or granting calendar permissions first?

```bash
cd HorizonLens
./scripts/run-app.sh --demo
```

Hover over the resting notch or pill (or click the menu bar icon) to explore the expanded Island, switch meetings in the agenda, and try keyboard navigation.

### Packaging & Publishing a `.dmg` Locally

To build a distributable drag-to-Applications `.dmg`, `.zip`, and `SHA256SUMS.txt` on your Mac (no CI runners needed):

```bash
cd HorizonLens
./scripts/package-dmg.sh --release --universal
```

Pass `--sign-identity "Developer ID Application: ..."` and `--notarize` (with `APPLE_NOTARY_KEYCHAIN_PROFILE` or `APPLE_ID` + `APPLE_TEAM_ID` + `APPLE_APP_SPECIFIC_PASSWORD`) to sign and notarize for public distribution (without a Developer ID Application certificate, `package-dmg.sh` creates an ad-hoc signed DMG; Apple Development certificates are intentionally restricted to local installs). You can then publish the files in `HorizonLens/dist/` directly with `gh release create v1.0.0 HorizonLens/dist/*`.

### First-Time Setup & Permissions

When you launch HorizonLens normally, a short guided setup walks you through:

1. **Choose a calendar source** — Pick **macOS Calendar** (Apple Calendar, iCloud, Exchange, or any account already added to macOS) or **Google Calendar**, then allow calendar access when macOS prompts.
2. **Pick your calendars** — Select which calendars HorizonLens should watch.
3. **Configure essentials** — Turn on upcoming-meeting notifications, optional **Launch at Login** *(managed via macOS Login Items)*, and your preferred display mode.

> **Using Google Calendar directly?** Configure a Google OAuth client ID in your app configuration before selecting Google Calendar in onboarding. If you already sync Google through macOS **System Settings → Internet Accounts**, simply choose **macOS Calendar** — no OAuth setup required.

### Clean Uninstall

Remove HorizonLens cleanly from `/Applications` and `~/Applications`:

```bash
./scripts/uninstall.sh

# Also delete saved preferences, caches, and local app state
./scripts/uninstall.sh --purge-data
```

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
