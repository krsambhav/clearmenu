# ClearMenu

ClearMenu keeps the macOS menu bar manageable. Hide individual apps, save visibility layouts, and reveal everything for 15 seconds when you need it. Requires macOS 27 or later.

- Click the menu bar icon to view the active layout and its quick actions.
- Choose **Open ClearMenu** in the popover to manage layouts and app visibility.
- Press **Option–Command–M** to open search from anywhere, or **Command–K** to focus search inside ClearMenu.

## Permissions and behavior

On first launch, choose **Open Settings** and enable ClearMenu under **Privacy & Security → Device Control and Data Access** (the Accessibility permission on macOS 27). ClearMenu reads status item metadata using Accessibility and displays normal app icons from AppKit. It has no screen-capture code or Screen Recording permission requirement. Layouts are stored locally.

Visibility works at the app level. All menu bar items owned by the same app share a switch. Use the macOS menu bar’s standard Command-drag gesture to arrange visible items. Layouts save visibility. The macOS 27 visibility control is private and can change in system updates. Some system extras and Notification Center may be unavailable while a layout is hiding apps. **Hide Live Activities** is off by default. When ClearMenu detects a notch Live Activity through macOS menu bar events, it temporarily uses the per-app macOS menu bar switches to keep app icons hidden. This compatibility method requires Full Disk Access for the protected menu bar preferences. ClearMenu restores switches it changed when the activity ends or the app quits. macOS controls may remain visible during a Live Activity. **Reveal all** or quitting ClearMenu releases the visibility control.

## Build

Install Node.js 22 or newer and the Xcode Command Line Tools. Run:

```sh
./scripts/build.sh
open build/ClearMenu.app
```

The script builds the shadcn interface, compiles the AppKit host, and verifies the signed bundle. The packaged app runs offline.

For repeated local installs, run `./scripts/setup-local-signing.sh` once before building. Future builds use the same certificate and app identifier. Install updates at the same path, normally `/Applications/ClearMenu.app`. The first move from an ad-hoc build to the local certificate can require granting access again. Keep the local signing identity for future updates.

## Test

```sh
cd ui
npx playwright install webkit
npm test
cd ..
./scripts/native-test.sh
```

Run the native test from a macOS 27 desktop session after building. It launches an isolated copy of ClearMenu and a temporary status item, exercises the actual WebKit bridge and macOS visibility API, and checks saved layouts. It injects the fixture into the app list so the test can run without granting Accessibility to the temporary copy. The WebKit suite covers filter and search behavior, keyboard navigation, layout management, pending and failed operations, settings handoff, and light and dark layouts at the supported window sizes.
