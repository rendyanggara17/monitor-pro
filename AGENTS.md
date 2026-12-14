# AGENTS.md — repository root

This checkout contains two things:

| Path | What it is | Rules |
|---|---|---|
| `MonitorPro/` | The active standalone tool: menu bar app + CLI for resolution/HiDPI, brightness, night mode, virtual displays. | **Read `MonitorPro/AGENTS.md` before changing anything here.** |
| `BetterDummy/`, `BetterDummyHelper/`, `BetterDummy.xcodeproj/`, `docs/` | Original BetterDisplay/BetterDummy sources. Kept as reference. | Do not modify unless the task explicitly targets them. |

## Environment

- macOS 26.7.2, arm64 (M4 Pro), Swift 6.3 compiler.
- **Only Xcode Command Line Tools are installed**: `xcodebuild` is unavailable.
  Build Swift code with `swiftc` (see `MonitorPro/build.sh`).
- No SwiftPM dependencies, no Xcode project for `MonitorPro`.
- Reference display: **Mi 27 NU**, 3840×2160, 27″, ~163 ppi, external.
  Preferred modes: **3360×1890 HiDPI** and **3008×1692 HiDPI**.
- On this machine MonitorPro is installed at `/Applications/MonitorPro.app`
  (2026-12-14) and `BetterDisplay.app` was moved to `~/.Trash/BetterDisplay.app`.

## Active project quick start

```bash
cd MonitorPro
./build.sh
make install                # → /Applications/MonitorPro.app
open build/MonitorPro.app

BIN="build/MonitorPro.app/Contents/MacOS/MonitorPro"
"$BIN" list
"$BIN" modes main
"$BIN" gamma read main     # 1.000 = neutral gamma
"$BIN" ddc read main       # external brightness over DDC/CI
```

## Non-obvious constraints (details in `MonitorPro/AGENTS.md`)

- Gamma tables are tied to the process that sets them and vanish when it exits;
  the menu bar app must be running for night mode/software dimming to persist.
  CLI commands auto-start it and `--no-launch` disables that.
- Private APIs (`CGVirtualDisplay`, `IOAVService`, `DisplayServices`) are used
  via header declarations + `dlopen`/`dlsym`, never linked directly.
- Settings key is `vendor|model|serial` (no display name), stored in
  `UserDefaults` suite `local.monitorpro.settings`.
- Virtual displays live only while their process lives; mirror direction is
  physical → virtual.
- Quit BetterDisplay/f.lux before judging gamma or recapturing the baseline.
