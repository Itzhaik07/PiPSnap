# PiPSnap

A small macOS menu-bar app that snaps picture-in-picture windows to nine spots on the screen: the corners, the edges and the center.

Built for browser picture-in-picture windows (Chrome, Edge, Brave, Arc, Firefox) and the macOS system one (Safari, TV, QuickTime).

## Install

1. Download the latest `PiPSnap-x.y.zip` from the [Releases page](../../releases/latest) and unzip it.
2. Move `PiPSnap.app` to your Applications folder and open it.
3. macOS will block it the first time, because the app isn't notarized by Apple. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.
4. Turn on PiPSnap under **Privacy & Security → Accessibility**. It needs this to move other apps' windows.

Requires macOS 13 or later, on Apple silicon or Intel.

## Use

| | Left | Middle | Right |
|---|---|---|---|
| **Top** | `⌃⌥Q` | `⌃⌥W` | `⌃⌥E` |
| **Middle** | `⌃⌥A` | `⌃⌥S` | `⌃⌥D` |
| **Bottom** | `⌃⌥Z` | `⌃⌥X` | `⌃⌥C` |

- `⌃⌥` with numpad 1–9 does the same.
- `⌃⌥=` and `⌃⌥-` make the window bigger or smaller, or drag its edges. A snapped window stays in its spot while it changes size.
- Drag the window near a spot and a highlight shows where it will land. Drop it anywhere else to leave it there, or hold `⌥` to drag without snapping.
- With the system picture-in-picture, hold `⌘` while dragging to place it freely; macOS moves it to a corner otherwise.

### Your own positions

Put the window where you want it (hold `⌥` while dragging so it doesn't snap), then right-click it and choose **Save Custom Position**, or choose that from the menu-bar menu. Saved positions work like the default ones: drag to them, resize in place, or press `⌃⌥1` to `⌃⌥9`. Rename or delete them from either menu.

Turn any of the nine default positions on or off under **Default Positions** in the menu.

## Updates

PiPSnap asks GitHub once a day whether there is a new version. If there is, its menu-bar icon gets a dot and the menu offers the update; nothing is downloaded or installed until you choose it. Turn this off with **Check Automatically** in the menu, or use **Check for Updates…** at any time.

Only updates signed with the same certificate as the copy you have are installed.

## Build

Needs the Xcode Command Line Tools.

```bash
bash build.sh            # builds PiPSnap.app here
bash build.sh install    # also copies it to /Applications and opens it
```

Without the original signing certificate the build is signed ad hoc. It works, but macOS asks for Accessibility permission again after each rebuild, and it can't install the official updates.
