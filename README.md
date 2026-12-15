# ClearMenu

[Download ClearMenu for Apple silicon](https://github.com/krsambhav/clearmenu/releases/latest) · Requires macOS 27 or later.

Unzip ClearMenu, drag it to Applications and open it. Choose **Open ClearMenu** from its menu bar icon to search, filter and switch individual apps on or off. **Reveal for 15 seconds** temporarily restores items hidden by ClearMenu. Press **Option–Command–M** to open search or **Command–K** inside the window.

Version 1.1 uses one list. It imports your previously selected layout and leaves the original preferences intact. The popup shows the version and build number. Use **Check for Updates…** to download and install a signed update through Sparkle. ClearMenu also checks periodically for new releases. Older versions need a one-time manual installation.

## Switching icons

Use the app switch directly in ClearMenu. On shows the icon and off hides it. While a change is pending, the row shows **Showing…** or **Hiding…**. For running apps with accessible menu items, ClearMenu checks which app owns the icon at its menu bar position and automatically retries delayed switch changes. If it cannot confirm the result, **Retry** on the row repeats the same choice. Changing a switch during temporary reveal ends the reveal.

## Missing icons

- Enable ClearMenu in **System Settings → Privacy & Security → Device Control and Data Access** (Accessibility) so it can discover running menu bar apps. ClearMenu uses app icons and Accessibility metadata. It does not request Screen Recording.
- Check that the other app is running and has its menu bar icon enabled. Look under **System Settings → Menu Bar** too. **Allowed** means ClearMenu permits the item. macOS controls whether it fits in the available space.
- With Full Disk Access, turning a switch off and back on lets ClearMenu repair a disabled macOS app switch. If restoration fails, check permissions and choose **Retry**. All items owned by one app share a switch.
- Turn off **Hide new items** if newly detected apps should appear automatically.

## How hiding works

ClearMenu uses macOS per-app switches when available. It records which switches it turned off for restoration on quit. Without Full Disk Access, or when hiding Clock, Control Center or Live Activities, it can use a private macOS visibility control. That control may interfere with Notification Center and can change in system updates. During Live Activities some items may remain visible. Use **Reveal all** or quit to release the control.

## Build and test

Install Node.js 22 or later and the Xcode Command Line Tools. The build fetches a checksum-pinned Sparkle framework.

```sh
./scripts/build.sh
open build/ClearMenu.app
(cd ui && npx playwright install webkit && npm test)
./scripts/native-test.sh
```

For repeated local development, run `scripts/setup-local-signing.sh` once. For distribution, set `CLEARMENU_DEVELOPER_ID` to a Developer ID Application signing identity before building. Run `scripts/notarize.sh build/ClearMenu.app` with a configured notarytool keychain profile in `NOTARY_PROFILE`. Archive the stapled app with ditto and sign the final ZIP with Sparkle before publishing the feed. Forks should configure their own update URL and public key in native/Info.plist.

The native suite runs in a logged-in desktop session. It exercises the WebKit bridge, a temporary status item and the macOS visibility assertion. It tests protected switch changes against in-memory data.
