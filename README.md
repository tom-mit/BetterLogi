<p align="center">
  <img src="docs/AppIcon-iOS-Default-256@1x.png" alt="BetterLogi app icon" width="25%">
</p>

<h1 align="center">BetterLogi</h1>

A minimal macOS menu-bar app written in **Swift** to remap the side buttons of any standard mouse to any non-modifier key or shortcut, with per-application settings.

**Why BetterLogi?**  
I want to use the side buttons on my mouse, but I don't want to install a huge first-party app that requires security-sensitive permissions. Since current macOS does not natively support this, granting an app Accessibility permission is required. So the next best thing is to write a minimal implementation.

BetterLogi does one thing cleanly in fewer than 10,000 lines of code, and comes **without external dependencies** and **no network access**.

---

## Features

- **Side-Button Remapping:** Remaps standard HID buttons **4 (Back / `buttonNumber 3`)** and **5 (Forward / `buttonNumber 4`)** for *any* mouse.
- **Global & Per-App Profiles:**
  - Set global defaults for every app (e.g., `⌘Ö`/`⌘Ä` on German macOS or `⌘[`/`⌘]` on US macOS for Finder & Safari).
  - Define per-app profiles by `.app` picker, from recently active apps, or by **process name** (ideal for apps or helper tools without a unique bundle ID).
  - Per-app rules take priority over global rules.
- **Tap & Hold Modes:**
  - **Tap:** Emits a single key press/release on click (ideal for navigation and shortcuts).
  - **Hold:** Maps 1:1 `Down → keyDown` and `Up → keyUp` with reference-counted keys/modifiers and physical modifier awareness (think push-to-talk), protected against stuck keys across app switches, sleep, pause, and quit.
- **Interactive Side-View Diagram & Live Button Tester:** The illustration provides real-time side-button indicator.
- **Layout-Aware Live Labels:** Keeps physical virtual keycodes stable for applications while live-formatting displayed shortcuts to your active macOS input source (e.g., German QWERTZ ↔ US ANSI) using `UCKeyTranslate`.
- **Quick Preset & Conflict Detection:** One-click layout-matched preset for Safari/Finder (`⌘Ö`/`⌘Ä` or `⌘[`/`⌘]`), plus passive detection of running Logitech software (Logi Options+ / G HUB) via `NSWorkspace`.
- **Bilingual UI:** Full **German (`de`)** and **English (`en`)** localization via Xcode String Catalog (`Localizable.xcstrings`).

<table>
  <tr>
    <td width="67%" valign="top">
      <img src="docs/menu_en.png" alt="BetterLogi Menu" width="100%">
    </td>
    <td width="33%" valign="top">
      <img src="docs/popover_en.png" alt="BetterLogi Popover" width="100%">
    </td>
  </tr>
  <tr>
    <td width="67%" valign="top">
      <img src="docs/menu_de.png" alt="BetterLogi Menu" width="100%">
    </td>
    <td width="33%" valign="top">
      <img src="docs/popover_de.png" alt="BetterLogi Popover" width="100%">
    </td>
  </tr>
</table>


## Requirements

- **macOS 15.0+** (Apple Silicon `arm64`)
- **Xcode 27+** *(only needed when building from source)*
- macOS **Accessibility** permission (*System Settings → Privacy & Security → Accessibility*)

---

## Installation & Getting Started

### Option A: Download prebuilt app (GitHub Releases)

1. Download the latest `BetterLogi-v*-arm64.zip` (and optional `.sha256` checksum) from [GitHub Releases](https://github.com/tom-mit/BetterLogi/releases).
2. *(Optional)* Verify the download checksum:
   ```sh
   shasum -a 256 -c BetterLogi-v*-arm64.zip.sha256
   ```
3. Unzip the archive and move `BetterLogi.app` into `/Applications`.
4. **First launch & macOS Gatekeeper:** Prebuilt releases are compiled by GitHub Actions and **ad-hoc signed**, so macOS blocks the app after downloading it from a browser. Remove the quarantine attribute once before launching:
   ```sh
   xattr -dr com.apple.quarantine /Applications/BetterLogi.app
   ```
   *(Alternatively, try opening the app and click **Open Anyway** in **System Settings → Privacy & Security**.)*
5. Launch `BetterLogi.app` from `/Applications`. On first launch without Accessibility access, the Settings window opens automatically — click **Open Settings** and enable **BetterLogi** under *Privacy & Security → Accessibility*.
6. **Only now** enable **Launch at Login** in Settings.

> When updating an ad-hoc-signed release, macOS may require you to remove the old **BetterLogi** entry under *Privacy & Security → Accessibility* and re-enable it.

### Option B: Build from source (Xcode)

#### 1. Run from Xcode (development only)

1. Open `BetterLogi.xcodeproj` in Xcode.
2. *(Optional, recommended for local dev)* Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (gitignored) and enter your Apple Developer `DEVELOPMENT_TEAM` ID. Using a stable signing identity keeps macOS from revoking Accessibility permission after rebuilds. Without `Config/Local.xcconfig`, the project builds and runs tests out of the box with ad-hoc signing (*Sign to Run Locally*).
3. Press **`⌘R`** to build and run. This runs from Xcode's DerivedData folder — don't use it as your daily install (Xcode may delete DerivedData on Clean / DerivedData cleanup).
> Accessibility trust has to be granted on the first run and is keyed to (bundle ID, signing identity), so keeping them stable across rebuilds preserves the grant when you update the `/Applications` copy (rebuild → Quit → replace the `.app` → relaunch).

#### 2. Install the built app in `/Applications` using Xcode

1. With the `BetterLogi` scheme selected, choose **Edit Scheme… → Run → Build Configuration: Release**, then **Close**. (Use Release for the installed copy, not the Debug build `⌘R` produces.)
2. Choose **Product → Build (`⌘B`)**.
3. Quit any running BetterLogi (menu-bar icon → **Quit**).
4. Choose **Product → Show Build Folder in Finder** (or open `~/Library/Developer/Xcode/DerivedData/BetterLogi-*/Build/Products/Release/`), then copy `BetterLogi.app` into `/Applications`.
5. Launch it from `/Applications`. On first launch without Accessibility access, the Settings window opens automatically — click **Open Settings** and enable **BetterLogi** under *Privacy & Security → Accessibility* (remove any stale entry first if one points at an older build).
6. **Only now** enable **Launch at Login** in Settings. Launch at Login registers the bundle at its current location, so enabling it before installing would point the login item at DerivedData.

BetterLogi starts as a menu bar utility (`LSUIElement = YES`).

### Configure Your Buttons

- **Safari & Finder:** Click **Apply Preset** on the Global page (or record `⌘Ö`/`⌘Ä` on German QWERTZ, `⌘[`/`⌘]` on the US layout).
- **Per-App Profile:** Click **Add App Profile** → select the app (or choose **By Process Name…**) → bind **Back** / **Forward** to single keys (e.g., `R` / `T`) and select **Tap** or **Hold** mode.
- **Tip:** If Logi Options+ or G HUB is running in the background, BetterLogi displays a non-intrusive notice so you can avoid conflicting side-button mappings.

### Uninstall

1. Delete the app from `/Applications`
2. Remove `~/Library/Application Support/BetterLogi/`

---

## Configuration File

Settings are saved locally as pretty-printed JSON at:

```text
~/Library/Application Support/BetterLogi/config.json
```

Deleting the file resets BetterLogi to defaults on next launch. If the file ever becomes corrupted, BetterLogi preserves an auditable backup (`config.corrupted-<timestamp>.json`) before letting you reset.

---

## Troubleshooting

**Side buttons do nothing:**

1. **Check the pause state.** When *Remapping active* is off, BetterLogi completely stops the event tap, so no buttons are remapped. Toggle it back on from the menu-bar popover.
2. **Re-check Accessibility permission.** macOS can silently revoke it (especially after replacing the app with a differently signed build). Open *System Settings → Privacy & Security → Accessibility*, remove any stale BetterLogi entry, re-enable it, and restart BetterLogi.
3. **Look for a conflict notice.** If Logi Options+ or G HUB is running, it may claim the side buttons first. Quit it and test again.
4. **Check the menu-bar status.** If the event tap was disabled too often, BetterLogi enters a protection mode (`re-arm budget exceeded`) or reports failure. Use the **Restart** button in the menu or Settings to re-create the tap.
5. **Verify the profile actually matches.** Per-app profiles match by bundle ID, executable name, or localized name — apps launched via a wrapper or helper process (e.g., Steam) may appear under a different process name. Prefer **By Process Name…** for those, and remember per-app rules override global ones.
6. **Compare displayed labels with your keyboard layout.** `⌘Ö`/`⌘Ä` (German QWERTZ) and `⌘[`/`⌘]` (US ANSI) are the same physical keys; if the label looks wrong, the binding is usually still correct — BetterLogi formats labels live for your active input source.

**Settings won't save / banners appear:**

- **Corrupted config:** BetterLogi backs the file up as `config.corrupted-<timestamp>.json` and offers a reset — your previous settings remain recoverable in that backup.
- **Unsupported config schema:** If the config was written by a newer version, BetterLogi opens read-only and never overwrites it. Update BetterLogi, then use **Reload**.
- **Save errors:** Check disk space and permissions on `~/Library/Application Support/BetterLogi/` (directory must be writable, `0700`).

---

## License

Released under the MIT License.
