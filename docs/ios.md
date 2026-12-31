# Glassline on iPad and iPhone (sideload)

Glassline runs natively on iOS/iPadOS 14 and newer (arm64). The game code is the same
reconstruction that runs on PC, Android and in the browser; the port talks to the real
UIKit only through the app shell (file picker, safe area, exports) and keeps its own
emulated Apple layer for everything the original game used.

There is no App Store release: builds are **unsigned `.ipa` files** that you sign and
install yourself with your own Apple ID.

## Install a build

1. Get `glassline-ios-arm64-<version>-unsigned.ipa` — from the **iOS** workflow artifacts
   of your fork (Actions → iOS → run → Artifacts), or build it yourself (below).
2. Install [Sideloadly](https://sideloadly.io/) (Windows/macOS) or
   [AltStore](https://altstore.io/) and sign in with your Apple ID.
3. Drag the `.ipa` into Sideloadly (or AltStore), enter your Apple ID, and install.
   A free Apple ID works; the app expires after **7 days** — reinstall (Sideloadly) or
   let AltStore refresh it. With a paid developer account the build lasts a year.
4. On iPadOS/iOS 16 and newer, turn on **Developer Mode** once: Settings → Privacy &
   Security → Developer Mode → On (the device asks to restart). Without it a sideloaded
   app closes right after the launch screen.

## Your copy of the game

The port contains no game files. Put your own iPad `.ipa` of Mirror's Edge (1.1.48 or
newer) on the device in either way:

- In Glassline: **Browse…** on the Game tab → pick the `.ipa` in the document picker.
  The file is copied into the app's folder.
- From a computer: **AirDrop / Files app** → Glassline → `game` folder (the app's
  Documents folder is shared through the Files app), then the launcher finds it there.

An encrypted App Store copy works: only the resources are read, never the executable.

## Where your data lives

Everything is in the app's Documents folder, visible in the Files app under Glassline:

| Path | Contents |
|---|---|
| `game/` | the copy of the game you picked |
| `settings.json` | launcher and game settings |
| `levels/`, `skins/` | player levels, custom skins |
| `exports/` | exported levels (`.glevel`), skin textures, the Blender template, wallpapers |
| `music/` | your own music for the game (put files here from the Files app) |
| `medecomp.log` | the log of the last run (`medecomp.prev.log` — the one before) |
| `medecomp.env` | optional `KEY=VALUE` overrides for debugging |

## Controls

As on the iPad original and the Android port: swipe left/right to run and turn, up to
jump or climb, down to slide or drop, tap to stop, two-finger swipe left/right, tilt to
balance. Pause with the on-screen button or a two-finger downward swipe. Bluetooth
gamepads (MFi, Xbox, PlayStation) work, menus included. Text is typed with the system
keyboard.

## Multiplayer

MULTIPLAYER → EXTRAS works as on other platforms: CREATE GAME gives a four-character
room code, the friend enters it under JOIN GAME. Direct peer-to-peer uses the local
network when possible (iOS asks for the local network permission once) and the
MoonCellar relay otherwise; PC, Android and browser players can join the same rooms.

## Building

On macOS with Xcode (or its command line tools):

```sh
brew install meson ninja pkg-config gperf cmake
./build.sh ios            # build/ios/: sysroot with the dependencies + glassline-ios-arm64-…-unsigned.ipa
./build.sh ios 1.7        # the same, with a version in the name
```

The first run builds the dependencies (SDL2, OpenAL Soft, FFmpeg, cairo, freetype,
fontconfig, curl + OpenSSL, GameNetworkingSockets with protobuf, …) — everything
statically, about 40 minutes; later runs reuse `build/ios/sysroot`.

Without a Mac: push the branch to a GitHub fork and run the **iOS** workflow
(workflow_dispatch); the unsigned `.ipa` appears as an artifact. Dependencies and the
bundled libraries are cached between runs.

The app shell lives in `ios/` (Info.plist template, launch screen, CA bundle), the
packaging is `tools/ios_dist.py`, the platform bridge is `port/src/platform/ios.mm`,
the toolchain is `port/cmake/ios.cmake`, and the dependencies are built by
`ios/deps.sh`.

## Known differences from other platforms

- Intro videos are not shown (as on every platform of the port).
- HD texture generation needs Vulkan and stays PC-only (as on Android).
- The launcher does not update itself; install a new build the same way as the first.
- Avatars in MoonCellar profiles are not decoded (WebP needs gdk-pixbuf, as on Android).
- The app restarts in-process when the editor or the launcher asks for a relaunch:
  iOS does not allow a process to restart itself.
