//
//  CLI.swift
//  MonitorPro
//
//  Same binary, terminal mode. Run:
//    MonitorPro.app/Contents/MacOS/MonitorPro list
//

import Cocoa
import Dispatch

private var signalSource: DispatchSourceSignal?

enum CLI {
  static func run(_ args: [String]) -> Int32 {
    guard let command = args.first, command != "help", command != "--help", command != "-h" else {
      printHelp()
      return 0
    }
    let parsed = parse(Array(args.dropFirst()))

    switch command {
    case "list", "ls", "status":
      return list(verbose: command == "status")
    case "modes":
      return listModes(parsed)
    case "set":
      return setMode(parsed)
    case "brightness", "bright":
      return setBrightness(parsed)
    case "night":
      return setNight(parsed)
    case "reset":
      return reset(parsed)
    case "mirror":
      return mirror(parsed)
    case "ddc":
      return ddc(parsed)
    case "gamma":
      return gamma(parsed)
    case "vdisplay", "vd":
      return virtualDisplay(parsed)
    default:
      print("Unknown command: \(command)\n")
      printHelp()
      return 1
    }
  }

  // MARK: Argument parsing

  private struct Parsed {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []
  }

  private static func parse(_ args: [String]) -> Parsed {
    var parsed = Parsed()
    var index = 0
    while index < args.count {
      let arg = args[index]
      if arg.hasPrefix("--") {
        let name = String(arg.dropFirst(2))
        if index + 1 < args.count, !args[index + 1].hasPrefix("--") {
          parsed.options[name] = args[index + 1]
          index += 2
        } else {
          parsed.flags.insert(name)
          index += 1
        }
      } else {
        parsed.positional.append(arg)
        index += 1
      }
    }
    return parsed
  }

  // MARK: Agent process

  private static func agentIsRunning() -> Bool {
    let pid = ProcessInfo.processInfo.processIdentifier
    return NSRunningApplication.runningApplications(withBundleIdentifier: "local.monitorpro")
      .contains { $0.processIdentifier != pid }
  }

  private static func appBundleURL() -> URL? {
    if Bundle.main.bundleURL.pathExtension == "app" {
      return Bundle.main.bundleURL
    }
    // Launched as a bare executable: .../MonitorPro.app/Contents/MacOS/MonitorPro
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let candidate = executable
      .deletingLastPathComponent()   // MacOS
      .deletingLastPathComponent()   // Contents
      .deletingLastPathComponent()   // MonitorPro.app
    return candidate.pathExtension == "app" ? candidate : nil
  }

  /// Gamma tables are dropped when the process that created them exits (macOS
  /// ties them to the WindowServer connection). If a command leaves a
  /// non-neutral table behind, keep the menu bar app alive so it survives.
  private static func keepGammaAlive(for displays: [DisplayInfo], noLaunch: Bool) {
    let needsGamma = displays.contains { display in
      let settings = DisplayController.preparedSettings(for: display)
      let method = settings.useHardwareBrightness
        ? HardwareBrightness.shared.method(for: display) : .none
      let dim = (method == .none ? settings.brightness : 1)
        * (settings.nightEnabled ? settings.nightDim : 1)
      return dim < 0.999 || (settings.nightEnabled && settings.nightIntensity > 0.001)
    }
    guard needsGamma else { return }
    if agentIsRunning() { return }

    let warning = "Note: gamma changes revert when this command exits. Run MonitorPro.app to keep them.\n"
    guard !noLaunch, let appURL = appBundleURL() else {
      FileHandle.standardError.write(Data(warning.utf8))
      return
    }

    // LaunchServices refuses to open the bundle while this CLI process (which
    // lives inside the same bundle) is still running, so defer the open until
    // after we exit and detach it from this process.
    let quoted = "'" + appURL.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/bin/sh")
    helper.arguments = ["-c", "sleep 0.4; exec open -g \(quoted) >/dev/null 2>&1"]
    do {
      try helper.run()
      print("Starting MonitorPro.app to keep gamma/night mode active.")
    } catch {
      FileHandle.standardError.write(Data(warning.utf8))
    }
  }

  // MARK: Helpers

  private static func fail(_ message: String) -> Int32 {
    FileHandle.standardError.write(Data(("Error: " + message + "\n").utf8))
    return 1
  }

  private static func pad(_ text: String, _ width: Int) -> String {
    if text.count >= width { return String(text.prefix(width)) }
    return text + String(repeating: " ", count: width - text.count)
  }

  private static func resolve(_ spec: String, _ displays: [DisplayInfo]) -> [DisplayInfo] {
    let lower = spec.lowercased()
    if lower == "all" { return displays }
    if lower == "main" || lower == "primary" {
      let physical = displays.filter { $0.isMain && !$0.isVirtual }
      return physical.isEmpty ? displays.filter { $0.isMain } : physical
    }
    if let id = UInt32(spec) { return displays.filter { $0.id == id } }
    return displays.filter { $0.name.lowercased().contains(lower) }
  }

  private static func resolveOne(_ spec: String) -> DisplayInfo? {
    resolve(spec, DisplayService.online()).first
  }

  private static func parseSize(_ spec: String) -> (width: Int, height: Int)? {
    let cleaned = spec.lowercased()
      .replacingOccurrences(of: "×", with: "x")
      .replacingOccurrences(of: "*", with: "x")
      .replacingOccurrences(of: " ", with: "")
    let parts = cleaned.split(separator: "x").compactMap { Int($0) }
    guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
    return (parts[0], parts[1])
  }

  private static func layerText(_ settings: DisplaySettings) -> String {
    var layers: [String] = []
    if settings.nightWarmthEnabled { layers.append("warmth") }
    if settings.nightDimEnabled { layers.append("dim") }
    return layers.isEmpty ? "none" : layers.joined(separator: "+")
  }

  private static func modeLabel(_ mode: DisplayMode) -> String {
    var text = "\(mode.sizeLabel)\(mode.isHiDPI ? " HiDPI" : "")"
    if mode.isHiDPI {
      text += " (\(mode.pixelWidth)×\(mode.pixelHeight) render)"
    }
    text += " @\(Int(mode.refreshRate.rounded()))Hz"
    return text
  }

  /// Sizes the user reaches for most on the 4K 27" panel.
  private static let favoriteSizes: Set<String> = ["3360x1890", "3008x1692"]

  // MARK: list / modes

  private static func list(verbose: Bool) -> Int32 {
    let displays = DisplayService.online()
    guard !displays.isEmpty else { return fail("no displays found") }

    print("")
    print("  ID  name                          current                      panel ppi  type")
    print("  ──  ────────────────────────────  ───────────────────────────  ─────────  ─────")
    for display in displays {
      let current = display.current.map {
        "\($0.sizeLabel)\($0.isHiDPI ? " HiDPI" : "")"
      } ?? "-"
      let ppi = display.physicalPPI.map { "\(Int($0.rounded()))" } ?? "-"
      let type = display.isVirtual ? "virtual" : (display.isBuiltin ? "builtin" : "external")
      print("  \(pad(String(display.id), 2))  \(pad(display.name, 28))  \(pad(current, 27))  \(pad(ppi, 9))  \(type)")
    }
    print("")

    if verbose {
      for display in displays {
        let settings = DisplayController.preparedSettings(for: display)
        let hardware = HardwareBrightness.shared.method(for: display)
        let gamma = GammaController.shared.supports(display) ? "yes" : "no"
        print("  \(display.name)  [\(display.prefsKey)]")
        print("    brightness: \(Int((settings.brightness * 100).rounded()))%  method: \(hardware.rawValue)  gamma-table: \(gamma)")
        print("    night: \(settings.nightEnabled ? "on" : "off")  layers \(layerText(settings))  \(Int(settings.nightKelvin))K  strength \(Int((settings.nightIntensity * 100).rounded()))%  dim \(Int((settings.nightDim * 100).rounded()))%")
      }
      if !SettingsStore.shared.virtualDisplays.isEmpty {
        print("")
        print("  virtual display definitions:")
        for definition in SettingsStore.shared.virtualDisplays {
          print("    \(definition.name)  \(definition.width)×\(definition.height) @\(definition.scale)x  serial \(definition.serial)  mirror \(definition.mirrorTarget ?? "-")")
        }
      }
      if GammaController.shared.isGammaBlockedByBetterDisplay() {
        print("")
        print("  warning: BetterDisplay is running — it may overwrite gamma/night settings.")
        print("           quit it, then run: MonitorPro gamma recapture main")
      }
    }
    return 0
  }

  private static func listModes(_ parsed: Parsed) -> Int32 {
    guard let spec = parsed.positional.first else { return fail("usage: modes <display|main>") }
    guard let display = resolveOne(spec) else { return fail("display '\(spec)' not found") }
    let groups = DisplayService.menuModes(display)

    print("")
    print("  \(display.name) — \(display.currentSummary)")
    print("  HiDPI (Retina scaling):")
    for mode in groups.hiDPI {
      let marker = mode.matches(display.current) ? "▶" : " "
      let star = favoriteSizes.contains("\(mode.width)x\(mode.height)") ? "★" : " "
      print("   \(marker) \(star) \(modeLabel(mode))")
    }
    print("  Low resolution:")
    for mode in groups.low {
      let marker = mode.matches(display.current) ? "▶" : " "
      print("   \(marker) \(modeLabel(mode))")
    }
    print("")
    print("  set with: MonitorPro set \(display.id) <WIDTHxHEIGHT> [--low] [--refresh 60]")
    print("")
    return 0
  }

  // MARK: set

  private static func setMode(_ parsed: Parsed) -> Int32 {
    guard parsed.positional.count >= 2 else {
      return fail("usage: set <display|main> <WIDTHxHEIGHT> [--low] [--refresh 60]")
    }
    guard let display = resolveOne(parsed.positional[0]) else {
      return fail("display '\(parsed.positional[0])' not found")
    }
    guard let size = parseSize(parsed.positional[1]) else {
      return fail("invalid size '\(parsed.positional[1])' (use e.g. 2560x1440)")
    }
    let hiDPI = !parsed.flags.contains("low")
    let refresh = Double(parsed.options["refresh"] ?? "60") ?? 60

    guard let mode = DisplayService.mode(in: display, width: size.width, height: size.height, hiDPI: hiDPI, refresh: refresh) else {
      let available = DisplayService.menuModes(display).hiDPI.map { $0.sizeLabel }.joined(separator: ", ")
      return fail("no \(hiDPI ? "HiDPI " : "")\(size.width)×\(size.height) mode. Available HiDPI: \(available)")
    }

    let error = DisplayService.setMode(mode.mode, for: display.id)
    guard error == .success else {
      return fail("CoreGraphics error \(error.rawValue)")
    }
    print("OK  \(display.name) → \(modeLabel(mode))")

    // A mode change resets the gamma ramp. Gamma is process-bound, so rather
    // than write it here (and lose it when this process exits), ask the running
    // menu bar app to re-apply. If no app is running, start it.
    Thread.sleep(forTimeInterval: 0.9)
    var refreshed = DisplayService.online().first { $0.id == display.id }
    if refreshed == nil {
      refreshed = DisplayService.online().first { $0.prefsKey == display.prefsKey }
    }
    if let refreshed {
      SettingsStore.shared.requestReapply()
      keepGammaAlive(for: [refreshed], noLaunch: parsed.flags.contains("no-launch"))
    }
    return 0
  }

  // MARK: brightness

  private static func setBrightness(_ parsed: Parsed) -> Int32 {
    guard parsed.positional.count >= 2 else {
      return fail("usage: brightness <display|all> <0-100> [--software|--hardware]")
    }
    guard let percent = Double(parsed.positional[1]) else {
      return fail("invalid brightness '\(parsed.positional[1])'")
    }
    let displays = resolve(parsed.positional[0], DisplayService.online())
    guard !displays.isEmpty else { return fail("display '\(parsed.positional[0])' not found") }

    for display in displays {
      var settings = DisplayController.preparedSettings(for: display)
      settings.brightness = mpClamp(percent, 0, 100) / 100
      if parsed.flags.contains("software") { settings.useHardwareBrightness = false }
      if parsed.flags.contains("hardware") { settings.useHardwareBrightness = true }
      SettingsStore.shared.set(settings, for: display)
      let result = DisplayController.apply(display, settings: settings, restoreIfNeutral: true)
      print("OK  \(display.name) → \(Int((settings.brightness * 100).rounded()))%  [\(result.summary)]")
    }
    SettingsStore.shared.saveNow()
    keepGammaAlive(for: displays, noLaunch: parsed.flags.contains("no-launch"))
    return 0
  }

  // MARK: night

  private static func setNight(_ parsed: Parsed) -> Int32 {
    guard parsed.positional.count >= 2 else {
      return fail("usage: night <display|all> on|off [--kelvin 3400] [--intensity 0-100] [--dim 30-100] [--layers warmth|dim|both|none] [--no-warmth] [--no-dim]")
    }
    let turnOn = parsed.positional[1].lowercased() == "on"
    let displays = resolve(parsed.positional[0], DisplayService.online())
    guard !displays.isEmpty else { return fail("display '\(parsed.positional[0])' not found") }

    var layerSelection: (Bool, Bool)?
    if let layers = parsed.options["layers"]?.lowercased() {
      switch layers {
      case "warmth": layerSelection = (true, false)
      case "dim": layerSelection = (false, true)
      case "both", "all": layerSelection = (true, true)
      case "none": layerSelection = (false, false)
      default: return fail("invalid --layers '\(layers)' (use warmth, dim, both or none)")
      }
    }

    for display in displays {
      var settings = DisplayController.preparedSettings(for: display)
      settings.nightEnabled = turnOn
      if let kelvin = Double(parsed.options["kelvin"] ?? "") {
        settings.nightKelvin = mpClamp(kelvin, 2000, 6500)
      }
      if let intensity = Double(parsed.options["intensity"] ?? "") {
        settings.nightIntensity = mpClamp(intensity, 0, 100) / 100
      }
      if let dim = Double(parsed.options["dim"] ?? "") {
        settings.nightDim = mpClamp(dim, 30, 100) / 100
      }
      if let selection = layerSelection {
        settings.nightWarmthEnabled = selection.0
        settings.nightDimEnabled = selection.1
      }
      if parsed.flags.contains("no-warmth") { settings.nightWarmthEnabled = false }
      if parsed.flags.contains("no-dim") { settings.nightDimEnabled = false }

      SettingsStore.shared.set(settings, for: display)
      let result = DisplayController.apply(display, settings: settings, restoreIfNeutral: true)
      print("OK  \(display.name) → night \(turnOn ? "on" : "off")  layers \(layerText(settings))  \(Int(settings.nightKelvin))K  strength \(Int((settings.nightIntensity * 100).rounded()))%  dim \(Int((settings.nightDim * 100).rounded()))%  [\(result.summary)]")
    }
    SettingsStore.shared.saveNow()
    keepGammaAlive(for: displays, noLaunch: parsed.flags.contains("no-launch"))
    return 0
  }

  // MARK: reset / mirror

  private static func reset(_ parsed: Parsed) -> Int32 {
    guard let spec = parsed.positional.first else { return fail("usage: reset <display|all>") }
    let displays = resolve(spec, DisplayService.online())
    guard !displays.isEmpty else { return fail("display '\(spec)' not found") }
    for display in displays {
      // Forget the stored entry so preparedSettings() re-reads the monitor's
      // current backlight instead of forcing it to 100%.
      SettingsStore.shared.removeSettings(for: display)
      let settings = DisplayController.preparedSettings(for: display)
      _ = DisplayController.apply(display, settings: settings, restoreIfNeutral: true)
      print("OK  \(display.name) → defaults (brightness \(Int((settings.brightness * 100).rounded()))%, night off, gamma restored)")
    }
    SettingsStore.shared.saveNow()
    return 0
  }

  private static func mirror(_ parsed: Parsed) -> Int32 {
    guard parsed.positional.count >= 2 else {
      return fail("usage: mirror <secondary display> <master display|off>")
    }
    guard let secondary = resolveOne(parsed.positional[0]) else {
      return fail("display '\(parsed.positional[0])' not found")
    }
    if parsed.positional[1].lowercased() == "off" {
      let error = DisplayService.unmirror(display: secondary.id)
      guard error == .success else { return fail("CoreGraphics error \(error.rawValue)") }
      print("OK  \(secondary.name) → unmirrored")
      SettingsStore.shared.requestReapply()
      return 0
    }
    guard let master = resolveOne(parsed.positional[1]) else {
      return fail("display '\(parsed.positional[1])' not found")
    }
    let error = DisplayService.mirror(display: secondary.id, to: master.id)
    guard error == .success else { return fail("CoreGraphics error \(error.rawValue)") }
    print("OK  \(secondary.name) now mirrors \(master.name)")
    SettingsStore.shared.requestReapply()
    return 0
  }

  // MARK: ddc

  private static func ddc(_ parsed: Parsed) -> Int32 {
    guard let subcommand = parsed.positional.first,
          let spec = parsed.positional.dropFirst().first,
          let display = resolveOne(spec) else {
      return fail("usage: ddc read <display> | ddc set <display> <0-100>")
    }
    let hardware = HardwareBrightness.shared
    switch subcommand {
    case "read":
      print("  display: \(display.name) (id \(display.id))")
      print("  method: \(hardware.method(for: display).rawValue)")
      if let apple = AppleBrightness.get(display.id) {
        print("  Apple DisplayServices brightness: \(Int((apple * 100).rounded()))%")
      }
      if let reading = hardware.ddcReading(display) {
        let percent = Double(reading.current) / Double(reading.max) * 100
        print("  DDC VCP 0x10: current \(reading.current) / max \(reading.max)  (\(Int(percent.rounded()))%)")
      } else {
        print("  DDC VCP 0x10: no response")
      }
      return 0
    case "set":
      guard parsed.positional.count >= 3, let percent = Double(parsed.positional[2]) else {
        return fail("usage: ddc set <display> <0-100>")
      }
      let ok = hardware.rawDDCSet(display, percent: percent)
      if !ok { return fail("DDC write failed (monitor may not support DDC/CI)") }
      print("OK  \(display.name) → DDC brightness \(Int(percent.rounded()))%")
      return 0
    default:
      return fail("unknown ddc subcommand '\(subcommand)'")
    }
  }

  // MARK: gamma

  private static func gamma(_ parsed: Parsed) -> Int32 {
    guard let subcommand = parsed.positional.first,
          let spec = parsed.positional.dropFirst().first else {
      return fail("usage: gamma read <display|all> | gamma recapture <display|all> | gamma reset <display|all>")
    }
    let displays = resolve(spec, DisplayService.online())
    guard !displays.isEmpty else { return fail("display '\(spec)' not found") }

    switch subcommand {
    case "read":
      for display in displays {
        if let peaks = GammaController.shared.currentPeaks(display) {
          let baseline = GammaController.shared.baselinePeak(display) ?? 0
          print(String(
            format: "  %@  table peak r %.3f g %.3f b %.3f  baseline %.3f%@",
            display.name,
            peaks.0, peaks.1, peaks.2, baseline,
            baseline < 0.95 ? "  (baseline was dimmed by another app?)" : ""
          ))
        } else {
          print("  \(display.name)  no adjustable gamma table")
        }
      }
      return 0
    case "recapture":
      for display in displays {
        GammaController.shared.restore(display)
        Thread.sleep(forTimeInterval: 0.15)
        let ok = GammaController.shared.recapture(display)
        _ = DisplayController.apply(display, settings: DisplayController.preparedSettings(for: display), restoreIfNeutral: true)
        print(ok ? "OK  \(display.name) → gamma baseline recaptured" : "Error: \(display.name) has no adjustable gamma table")
      }
      SettingsStore.shared.saveNow()
      return 0
    case "reset":
      for display in displays {
        GammaController.shared.restore(display)
        print("OK  \(display.name) → gamma baseline restored")
      }
      return 0
    default:
      return fail("unknown gamma subcommand '\(subcommand)'")
    }
  }

  // MARK: virtual displays

  private static func virtualDisplay(_ parsed: Parsed) -> Int32 {
    guard let subcommand = parsed.positional.first else {
      return fail("usage: vdisplay create <WIDTHxHEIGHT> [--scale 2] [--diagonal 27] [--mirror display] | vdisplay list | vdisplay clear")
    }

    switch subcommand {
    case "list":
      let definitions = SettingsStore.shared.virtualDisplays
      if definitions.isEmpty { print("No virtual display definitions.") ; return 0 }
      for definition in definitions {
        print("  \(definition.name)  \(definition.width)×\(definition.height) @\(definition.scale)x  serial \(definition.serial)  mirror \(definition.mirrorTarget ?? "-")")
      }
      return 0

    case "clear":
      VirtualDisplayManager.shared.discardAll()
      print("OK  stored virtual display definitions cleared")
      return 0

    case "create":
      guard parsed.positional.count >= 2, let size = parseSize(parsed.positional[1]) else {
        return fail("usage: vdisplay create <WIDTHxHEIGHT> [--scale 2] [--diagonal 27] [--mirror display]")
      }
      let scale = Int(parsed.options["scale"] ?? "2") ?? 2
      let diagonal = Double(parsed.options["diagonal"] ?? "27") ?? 27
      let name = parsed.options["name"] ?? "MonitorPro \(size.width)×\(size.height)"
      var mirrorKey: String?
      if let mirrorSpec = parsed.options["mirror"] {
        guard let target = resolveOne(mirrorSpec) else { return fail("mirror display '\(mirrorSpec)' not found") }
        mirrorKey = target.prefsKey
      }
      let definition = VirtualDisplayDefinition(
        name: name,
        width: size.width,
        height: size.height,
        scale: scale,
        refreshRate: 60,
        diagonalInches: diagonal,
        serial: UInt32.random(in: 1 ... UInt32.max),
        mirrorTarget: mirrorKey
      )
      let manager = VirtualDisplayManager.shared
      let persist = parsed.flags.contains("persist")
      guard let displayID = manager.create(definition, persist: persist, scheduleMirror: true) else {
        return fail("could not create virtual display (scale × size must stay ≤ 8192 px)")
      }

      print("OK  virtual display created, CGDirectDisplayID \(displayID)")
      print("    \(size.width)×\(size.height) @\(scale)x — it lives while this command runs.")
      if persist {
        print("    saved: the menu bar app will recreate it on launch (--persist).")
      }
      if mirrorKey != nil {
        print("    mirroring will be applied in ~1 s.")
      }
      print("    press Ctrl+C to remove it.")
      holdVirtualDisplay(manager)
      return 0

    default:
      return fail("unknown vdisplay subcommand '\(subcommand)'")
    }
  }

  private static func holdVirtualDisplay(_ manager: VirtualDisplayManager) {
    signal(SIGINT, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    source.setEventHandler {
      manager.unmirrorAll()
      print("\nRemoving virtual display.")
      exit(0)
    }
    source.resume()
    signalSource = source
    RunLoop.main.run()
  }

  // MARK: help

  private static func printHelp() {
    print("""
    MonitorPro — resolution / brightness / night warmth for macOS

    USAGE
      MonitorPro list [status]              list displays (status includes settings)
      MonitorPro modes <display|main>       list selectable modes
      MonitorPro set <display|main> <WxH> [--low] [--refresh 60] [--no-launch]
                                            switch mode (HiDPI by default)
      MonitorPro brightness <display|all> <0-100> [--software|--hardware] [--no-launch]
      MonitorPro night <display|all> on|off [--kelvin 3400] [--intensity 0-100] [--dim 30-100]
                                            [--layers warmth|dim|both|none] [--no-warmth] [--no-dim]
                                            [--no-launch]
      MonitorPro reset <display|all>        defaults: keep hardware brightness, night off, gamma restored
      MonitorPro mirror <secondary> <master|off>
      MonitorPro ddc read|set <display> [0-100]     raw DDC/CI test (brightness VCP 0x10)
      MonitorPro gamma read <display|all>           show live gamma table peaks
      MonitorPro gamma recapture|reset <display|all>
      MonitorPro vdisplay create <WxH> [--scale 2] [--diagonal 27] [--mirror display] [--persist]
                                            create + hold a HiDPI virtual display
      MonitorPro vdisplay list | clear
                                            list / forget saved virtual displays

    DISPLAY SELECTOR
      main | all | node id (see list) | part of the display name

    GAMMA NOTES
      Gamma tables are tied to the process that sets them and revert when it
      exits. Commands that leave a non-neutral table auto-start MonitorPro.app
      so night mode survives; pass --no-launch to disable that. Inspect the
      live table with: MonitorPro gamma read main

    EXAMPLES
      MonitorPro set main 2560x1440          27" 4K, “looks like 2560×1440” HiDPI
      MonitorPro set main 3840x2160 --low    native 4K, no scaling
      MonitorPro brightness main 60
      MonitorPro night main on --kelvin 3000 --intensity 60 --dim 80
      MonitorPro vdisplay create 2880x1620 --scale 2 --mirror main
    """)
  }
}
