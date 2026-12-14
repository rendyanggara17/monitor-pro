# AGENTS.md — MonitorPro

Read this before changing code. It explains how the tool is wired, the
invariants that are easy to break, and how to verify a change on the reference
machine.

---

## 1. What this is

A small, hackable macOS menu bar app **and** CLI for one job: control how a
display looks and scales.

- Resolution / HiDPI ("looks like" size) switching.
- Brightness: real backlight (DDC/CI or Apple DisplayServices) with gamma
  fallback.
- Night mode: warm tint + extra dim through the gamma table.
- Optional virtual displays (`CGVirtualDisplay`) for HiDPI sizes the panel does
  not expose natively.

One binary, two modes:

```
no arguments  → NSApplication menu bar app
any argument  → CLI (same binary)
```

Keep it dependency-free: **AppKit + CoreGraphics + IOKit only**, no SwiftUI, no
SwiftPM, no Xcode project.

---

## 2. Environment and hard constraints

- Reference machine: macOS 26.7.2, arm64 (M4 Pro), Swift 6.3 compiler.
- Only **Xcode Command Line Tools** are installed. `xcodebuild` does **not**
  exist. Build with `swiftc` through `build.sh`.
- Compile with `-swift-version 5` (the code is not Swift 6 concurrency-safe).
- `build.sh` compiles with `-Osize -whole-module-optimization`, links with
  `-dead_strip`, then runs `strip -x`. The binary is ~300 KB; the running app
  idles around 13–20 MB RSS (AppKit baseline, not our allocations). Keep it
  that way: no new frameworks, no per-refresh re-enumeration of modes, no
  timers that poll. If you add a cache, make sure it is bounded and pruned when
  displays change.
- Private APIs are accessed without linking:
  - `CGVirtualDisplay*` → declared in `Sources/PrivateAPI.h`, linked with
    `-undefined dynamic_lookup`.
  - `IOAVService*` and `DisplayServices*` → `dlopen`/`dlsym` in
    `Sources/Core/DDC.swift`. Never add `-framework` for these.
- All private API use must degrade gracefully when a symbol is missing.
- Reference display: **Mi 27 NU**, vendor `25001`, model `40965`, serial `0`,
  3840×2160 native, 601×330 mm, ~163 ppi, external. Current preferred modes:
  **3360×1890 HiDPI** and **3008×1692 HiDPI** (both native, no virtual display
  needed).
- Installed app: `/Applications/MonitorPro.app`. The old `BetterDisplay.app`
  was moved to Trash on 2026-12-14; do not install it back unless asked.
- Branding: app icon and menu bar item use the 🖥️ emoji (see
  `Tools/make_icon.swift` and `AppDelegate`). Keep them in sync.

---

## 3. Build / run / test

```bash
cd MonitorPro

./build.sh                  # or: make
make install                # build + copy to /Applications/MonitorPro.app
open build/MonitorPro.app   # menu bar app
make cli                    # build + list displays

BIN="build/MonitorPro.app/Contents/MacOS/MonitorPro"
"$BIN" list
"$BIN" modes main
"$BIN" gamma read main      # live gamma peaks (1.000 = neutral)
"$BIN" ddc read main        # raw DDC/CI VCP 0x10
```

`make clean` removes `build/`. `build/` is gitignored.

The app icon is generated at build time by `Tools/make_icon.swift` (emoji +
gradient → `.icns`, cached as `build/AppIcon.icns`). The menu bar item uses the
same emoji as text. Change both emoji in one place each: the generator and
`AppDelegate`'s status item.

---

## 4. Runtime model (read this twice)

### Entry point

`Sources/main.swift`:

```
CommandLine.arguments.dropFirst()
├─ not empty → exit(CLI.run(args))
└─ empty     → NSApplication + AppDelegate, .accessory activation policy
```

### Menu bar app (`Sources/App/AppDelegate.swift`)

- Creates the status item; the menu is built lazily in `menuNeedsUpdate`.
- On launch: `VirtualDisplayManager.startSavedDisplays()` then `refreshAll()`
  immediately and again after 0.8 s (WindowServer needs a moment).
- Observers: screen wake, `didChangeScreenParameters`, CG reconfiguration
  callback, and a **distributed notification** from CLI processes.
- On terminate: unmirror physical displays, restore gamma tables it applied,
  `SettingsStore.saveNow()`.

### CLI (`Sources/CLI.swift`)

- Parses `--key value` options and `--flag`s, resolves displays
  (`main` / `all` / numeric id / name substring), calls the same core code as
  the app, then exits.
- `vdisplay create` is the only long-running command: it holds `RunLoop.main`
  and removes the display on Ctrl+C (SIGINT).

### Gamma ownership — the most important gotcha

**A gamma table only lives as long as the process that set it.** On current
macOS, when a CLI invocation exits, WindowServer drops the table it installed.
This was verified with a set-then-exit probe: the table reads back as 1.0 in a
new process.

Consequences:

1. The menu bar app is **the only process that may own gamma**. CLI commands
   that change settings call `saveNow()`; commands that change the display
   configuration (mode switch, mirror/unmirror) call
   `SettingsStore.shared.requestReapply()` and must **not** write gamma
   themselves, because their table dies with them and can wipe the app's table
   when they exit. This was a real bug: `set` used to leave night mode off.
2. `CLI.keepGammaAlive(...)` checks whether the saved settings need gamma; if
   yes and the app is not running, it starts the app (detached, deferred by
   0.4 s) so the effect survives. `--no-launch` disables that.
3. `SettingsStore.saveNow()` posts `local.monitorpro.settingsChanged` through
   `DistributedNotificationCenter`, with a per-process `sender` token.
4. The app ignores its own token, calls `SettingsStore.reload()` for CLI
   senders, then `GammaController.invalidateCache()`, then refreshes. Without
   `reload()` the app re-applies stale in-memory settings — this was a real bug.
5. Do **not** call `/usr/bin/open` directly from the CLI while it is still
   running: LaunchServices thinks the app is already running and fails with
   `-600`. Defer it (see `keepGammaAlive`).

---

## 5. Apply pipeline

```
CLI command / menu action
        │
        ▼
SettingsStore.update → DisplaySettings (persist JSON, debounce 0.5 s)
        │
        ▼
DisplayController.apply(display, settings)
        │
        ├─ HardwareBrightness.method(for:) → .apple | .ddc | .none
        │      .apple → DisplayServicesSetBrightness
        │      .ddc   → IOAVService write (async queue, de-duplicated)
        │
        └─ gamma needed?
               dim  = (hardware == .none ? brightness : 1)
                    × (night && nightDimEnabled ? nightDim : 1)
               warm = ColorTemperature.multipliers(
                        night && nightWarmthEnabled ? nightKelvin : 6500,
                        night && nightWarmthEnabled ? nightIntensity : 0)
               neutral → GammaController.restore()
               else    → GammaController.apply(dim:kelvin:intensity:)
```

`ApplyResult.summary` is printed by the CLI, e.g. `[DDC hardware + gamma]`.

Important: `DisplayController.preparedSettings(for:)` creates defaults that
**preserve the monitor's current backlight** instead of forcing 100%.

---

## 6. Resolution pipeline (`Sources/Core/Displays.swift`)

1. `CGGetOnlineDisplayList` → enumerate ids; names come from `NSScreen`.
2. `CGDisplayCopyAllDisplayModes` with
   `kCGDisplayShowDuplicateLowResolutionModes` → otherwise HiDPI duplicates are
   hidden. Mode lists are **lazy and cached** (`DisplayService.modes(for:)`);
   `online()` does not read them. `invalidateModes()` clears the cache and the
   gamma write cache.
3. `DisplayMode.isHiDPI == pixelWidth > width` (2× render then downscale).
4. `menuModes(_:)` filters to sane sizes (≥1280 wide, ≥720 high, ≥59 Hz) and
   one entry per logical width.
5. Switching: `CGBeginDisplayConfiguration` →
   `CGConfigureDisplayWithDisplayMode` → `CGCompleteDisplayConfiguration`
   (`permanently`, so it survives reboot).
6. A mode change **resets the gamma table**. The app re-applies after its own
   mode changes; CLI `set` delegates to the app via `requestReapply()`
   (see §4) instead of writing gamma locally.

`DisplayInfo.prefsKey` is `"vendor|model|serial"` (`noserial` when serial is 0).
**Do not add the name**: macOS renames a mirrored display to "Display 1" and
would orphan its settings.

---

## 7. Brightness pipeline (`HardwareBrightness.swift`, `DDC.swift`)

Priority:

1. `.apple` — built-in/Apple displays via private
   `DisplayServicesGetBrightness` / `DisplayServicesSetBrightness`.
2. `.ddc` — external displays over `IOAVService*`, VCP `0x10`.
3. `.none` — callers fall back to gamma dimming.

DDC details:

- I²C chip `0x37`, data address `0x51`.
- Write packet: `[0x84, 0x03, vcp, hi, lo, checksum]`.
- Read packet: `[0x82, 0x01, vcp, checksum]`; reply checksum seed `0x50`.
- The `DCPAVServiceProxy` is matched to a display via `ProductAttributes`
  (vendor/product/name/serial) collected from `AppleCLCD2` /
  `IOMobileFramebufferShim` entries in the IO registry.
- Writes happen on a serial queue and skip duplicate raw values
  (`lastRaw`). Reads are synchronous (~50 ms); never do them on a UI hot path
  more than necessary.
- A read is rejected when `max == 0`, `max == 0xFFFF` (buffer never filled) or
  `current > max`. Without this, a failed read after a mode switch shows
  `65535/65535`.
- Negative detection is **not** cached forever: a failed probe is retried after
  10 s, because the first DDC read after a mode switch/wake can fail.
- `HardwareBrightness.prune(keeping:)` drops cached services for displays that
  disappeared (called from `refreshAll`), so retained `IOAVService` handles do
  not go stale after unplug/replug.
- Virtual displays are never probed.

`ddc read`/`ddc set` are diagnostics; normal UI changes go through
`DisplaySettings.brightness` + `useHardwareBrightness`.

---

## 8. Night mode / gamma (`Sources/Core/Gamma.swift`)

- Gamma is read/written with **256 entries**. Requesting 0 entries fails on
  current macOS (error 1001 / 0 samples).
- The untouched table is captured once per display and persisted as
  `GammaBaseline` (`red/green/blue` + count). The CLI and app share it, so they
  do not compound dimming.
- Warmth uses Tanner Helland's black-body approximation, normalized to 6500 K,
  then blended by `nightIntensity`.
- Night mode has two independent layers under the `nightEnabled` master:
  `nightWarmthEnabled` (kelvin + intensity) and `nightDimEnabled` (nightDim).
  A disabled layer contributes a neutral multiplier (1.0 / 6500 K / 0
  intensity); both disabled means the gamma table is restored.
- `GammaController.apply` writes `baseline × dim × channelMultiplier`.
- Identical requests are de-duplicated: `lastWrite` caches the last values and
  `liveMatches(...)` reads the live peak back before skipping. This makes
  `refreshAll()` cheap (no 256-entry write on every wake event) without losing
  gamma when another process wiped the table. `invalidateCache()` forces the
  next write and is called from `DisplayService.invalidateModes()` and from the
  app's distributed-notification handler.
- `appliedIDs` tracks displays this process modified; quitting restores only
  those.
- Mode changes / wake reset the table, so the app re-applies on notifications.
- If a baseline was captured while another app (BetterDisplay, f.lux, Night
  Shift) was dimming, its peak is < 1.0. `baseline(for:)` auto-heals when the
  live table becomes clean and neutral again (peak > 0.95, channels equal).
  `gamma read` exposes peaks for diagnosis; `gamma recapture` forces a fresh
  baseline.

---

## 9. Virtual displays and mirroring (`VirtualDisplays.swift`)

- `CGVirtualDisplayDescriptor` → `CGVirtualDisplay` →
  `CGVirtualDisplaySettings` with `hiDPI = 1` for 2× rendering.
- Mode ladder is generated from the requested logical size (1280 … width).
- Hard limit: `width × scale ≤ 8192` and `height × scale ≤ 8192`.
- A virtual display exists **only while the process does**. Definitions can be
  persisted (`VirtualDisplayDefinition`) so the app recreates them on launch.
  CLI `vdisplay create` defaults to **not persisted**; `--persist` opts in.
- To get Retina scaling on a physical panel, the **physical display mirrors the
  virtual display** (virtual = master). Mirror is applied ~1 s after creation
  because the display needs to register first.
- Always unmirror before discarding a virtual display or quitting; otherwise the
  physical display may keep a dead mirror target until the system cleans up.
- `DisplayService` identifies virtual displays by vendor `0xF0F0`.

---

## 10. Settings model (`SettingsStore.swift`)

- Suite: `UserDefaults(suiteName: "local.monitorpro.settings")`. **Never** use
  the bundle id as the suite name (macOS logs a warning and ignores it).
- Entire state is one JSON blob under key `state.v1`:

```swift
StoredState {
  settings: [prefsKey: DisplaySettings]
  virtualDisplays: [VirtualDisplayDefinition]
  gammaBaselines: [prefsKey: GammaBaseline]
}
```

- `DisplaySettings`: `brightness` (0.05…1), `useHardwareBrightness`,
  `nightEnabled`, `nightKelvin`, `nightIntensity`, `nightDim`,
  `nightWarmthEnabled`, `nightDimEnabled`.
  `init(from:)` supplies defaults for every field — **add new fields there**,
  otherwise old blobs break decoding.
- Saves are debounced 0.5 s (`saveSoon`); CLI paths that must be visible to the
  app call `saveNow()`.
- `requestReapply()` posts the same notification with a different sender token.
  Use it after a CLI display-configuration change (mode, mirror); the app then
  reloads and re-applies. Do not confuse it with `saveNow()` (which also writes
  JSON).
- `reset` uses `removeSettings` + `preparedSettings`, not
  `resetSettings` (which would force brightness to 100%).

---

## 11. File map

| File | Responsibility |
|---|---|
| `Sources/main.swift` | CLI vs GUI dispatch |
| `Sources/CLI.swift` | argument parsing, all commands, help, gamma persistence helper |
| `Sources/App/AppDelegate.swift` | status item, menu, observers, virtual display actions, login item |
| `Sources/App/ControlsWindow.swift` | AppKit control panel, sliders/checkboxes |
| `Sources/Core/Displays.swift` | enumeration, modes, HiDPI detection, set mode, mirror |
| `Sources/Core/SettingsStore.swift` | JSON persistence, debounce, distributed notification |
| `Sources/Core/DisplayController.swift` | settings → hardware + gamma application |
| `Sources/Core/HardwareBrightness.swift` | method detection, async DDC writes |
| `Sources/Core/DDC.swift` | IOAVService + DisplayServices `dlopen`, DDC protocol |
| `Sources/Core/Gamma.swift` | baseline capture, warm/dim math, restore, peaks |
| `Sources/Core/VirtualDisplays.swift` | create/destroy/mirror virtual displays |
| `Sources/PrivateAPI.h` | minimal `CGVirtualDisplay` declarations |
| `Tools/make_icon.swift` | renders the emoji app icon and packs `AppIcon.icns` |
| `Info.plist` | bundle id `local.monitorpro`, `LSUIElement`, `CFBundleIconFile` |
| `build.sh` / `Makefile` | build, icon generation, ad-hoc codesign, install target |

---

## 12. Invariants and sharp edges

- **Never** put the display name in `prefsKey`; mirroring renames displays.
- `main` selector prefers a physical non-virtual display.
- Favorites are duplicated on purpose: `AppDelegate.favorites` and
  `CLI.favoriteSizes` — update both (and the README table).
- `gamma read` is a separate process; it reads the live table owned by the app,
  so it is the correct way to verify gamma changes from the CLI.
- Gamma tables are shared globally per display, not per app. Document conflicts
  with BetterDisplay / f.lux / Night Shift instead of trying to out-muscle them.
- The app's distributed-notification handler must `reload()` before refresh.
- A CLI command that changes display configuration must not leave gamma applied
  by its own process; call `requestReapply()` and let the app own it.
- Mode lists must stay lazy: `DisplayService.online()` is called by refresh code
  and must not enumerate modes. Use `DisplayService.modes(for:)`.
- Caches that hold per-display state (modes, DDC services) must be invalidated /
  pruned on reconfiguration; otherwise a replug leaks stale handles.
- `open` from inside the same bundle must be deferred (see §4).
- Virtual display mirror direction: `physical → virtual`, never the reverse.
- Don't `kill -9` while mirroring; SIGINT/unmirror first.
- HDR can neutralize gamma effects; prefer SDR when testing night mode.
- `CGVirtualDisplay` serials are random per definition; keep them stable when
  editing a saved definition or settings keys change.
- All UI text is English; keep it that way for consistency.

---

## 13. Recipes

### Add a favorite resolution

1. `AppDelegate.buildResolutionMenu` → add `(width, height)` to `favorites`.
2. `CLI.favoriteSizes` → add `"WxH"` so `modes` shows ★.
3. Update the favorites table in `README.md`.

### Add a CLI command

1. Add `case` to `CLI.run`.
2. Implement a private static func; reuse `resolve`, `resolveOne`,
   `parseSize`, `fail`.
3. Call `SettingsStore.shared.saveNow()` after mutations so the app refreshes.
4. If the command changes modes/mirroring, call
   `SettingsStore.shared.requestReapply()` instead of applying gamma locally.
5. Call `keepGammaAlive(...)` if the command can leave non-neutral gamma.
6. Add usage to the error string and to `printHelp`.

### Add a brightness preset

`AppDelegate.buildBrightnessMenu` → the relative `[-5, 5]` nudges and the
`stride(from: 100, through: 5, by: -5)` list. The control panel slider is 1%
granular and snaps to whole percent.

### Add a night preset

`AppDelegate.buildNightMenu` → extend the kelvin / strength / dim arrays. Values
are stored as percent for intensity and dim, kelvin as absolute. Use
`setNightValue(_:)`; it saves and re-applies.

### Add a virtual display preset

`AppDelegate.buildVirtualMenu` + call
`makeVirtual(width:height:scale:name:diagonal:mirror:)`.

### Add a display setting

1. `DisplaySettings` property + default.
2. `init(from:)` decode-if-present fallback.
3. Apply it in `DisplayController.apply`.
4. Expose it in `ControlsWindow` and/or CLI.
5. Document it in `README.md`.

### Support another DDC VCP

Add a constant next to `vcpBrightness` in `DDCCore`; use
`DDCCore.read/write(service, vcp:value:)`.

### Change the app icon / menu bar emoji

1. `Tools/make_icon.swift` → `emoji`, `accent`, `topColor`, `bottomColor`.
2. `AppDelegate.applicationDidFinishLaunching` → the status item's
   `button.title` (keep it the same emoji).
3. Rebuild; `build/AppIcon.icns` is regenerated when the generator changes.
   `make clean` also forces regeneration.

---

## 14. Verification checklist (reference machine)

```bash
cd MonitorPro
./build.sh

BIN="build/MonitorPro.app/Contents/MacOS/MonitorPro"
"$BIN" list
# Mi 27 NU, id 1, current 3360×1890 HiDPI, panel 163 ppi, external

"$BIN" modes main
# ★ on 3008×1692 and 3360×1890; native 3840×2160 listed as low-res

"$BIN" gamma read main
# table peak r/g/b 1.000, baseline 1.000 when neutral

"$BIN" ddc read main
# method: ddc, VCP 0x10 max 100

"$BIN" night main on --kelvin 3500 --intensity 50 --dim 90
"$BIN" gamma read main        # peak ≈ 0.90 (red), lower green/blue
"$BIN" night main on --layers warmth
"$BIN" gamma read main        # red 1.000, green/blue lower
"$BIN" night main on --layers dim
"$BIN" gamma read main        # all channels equal ≈ dim
"$BIN" night main on --layers none
"$BIN" gamma read main        # 1.000 again
"$BIN" night main off
"$BIN" gamma read main        # back to 1.000

"$BIN" brightness main 47     # 1% granular, any 0-100 value
"$BIN" brightness main 25     # restore the user's preferred level

# Night mode must survive a CLI mode switch: the app re-applies it.
"$BIN" night main on --kelvin 3000 --intensity 60 --dim 80
"$BIN" set main 3008x1692
sleep 3; "$BIN" gamma read main   # still dimmed, not 1.000
"$BIN" set main 3360x1890
"$BIN" night main off
```

Footprint check (regression guard for the "small" requirement):

```bash
ls -l build/MonitorPro.app/Contents/MacOS/MonitorPro   # ~300 KB
PID=$(pgrep -f "MonitorPro.app/Contents/MacOS/MonitorPro")
ps -o rss= -p "$PID"                                   # ~13–20 MB idle
# Repeated refreshes must not grow it:
# post local.monitorpro.settingsChanged 20x, RSS stays flat.
```

GUI smoke test:

```bash
open build/MonitorPro.app
pgrep -lf "MonitorPro.app/Contents/MacOS/MonitorPro"
# open the menu bar icon, check Resolution/Brightness/Night sections
```

Virtual display smoke test (Ctrl+C removes it):

```bash
"$BIN" vdisplay create 2560x1440 --scale 2
"$BIN" list        # a second, "virtual" display appears
# Ctrl+C
"$BIN" vdisplay list   # must be empty (nothing persisted)
```

Definition of done for any change:

1. `make clean && make` succeeds.
2. CLI list/modes/gamma read still work.
3. Night on → peak changes; night off → peak 1.000.
4. No leftover virtual displays or mirror targets.
5. Settings left at the user's preferred state (brightness untouched unless the
   task asks).
6. `README.md` / this file updated when behavior or commands change.

---

## 15. Known limitations

- Physical PPI cannot change. 4K 27″ = ~163 ppi; 220 ppi is a 5K panel. HiDPI
  modes give Retina sharpness, not more physical density.
- 3360×1890 renders at 6720×3780 and is downscaled to 3840×2160; 3008×1692
  renders at 6016×3384. The former is sharper and heavier on the GPU.
- Gamma is global per display: another app that owns it will win. Quit
  BetterDisplay/f.lux and recapture before judging color.
- Private APIs can change between macOS releases. Fail soft: disable the
  affected feature, keep the rest working.
- The app is ad-hoc signed. For reliable "Launch at login", move it to
  `/Applications` first.
