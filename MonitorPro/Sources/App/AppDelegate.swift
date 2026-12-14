//
//  AppDelegate.swift
//  MonitorPro
//
//  Menu bar app: resolution switching, brightness, night warmth and virtual
//  HiDPI displays. Everything is also available through the CLI.
//

import Cocoa
import CoreGraphics
import ServiceManagement

extension Notification.Name {
  static let monitorProDisplayChanged = Notification.Name("MonitorProDisplayChanged")
}

private final class ClosureAction: NSObject {
  let handler: () -> Void
  init(_ handler: @escaping () -> Void) { self.handler = handler }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private var statusItem: NSStatusItem!
  private let menu = NSMenu()
  private var controlPanel: ControlPanelController?
  private var refreshWork: DispatchWorkItem?
  private var observers: [NSObjectProtocol] = []

  // MARK: Lifecycle

  func applicationDidFinishLaunching(_ notification: Notification) {
    monitorPro = self

    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    if let button = statusItem.button {
      // Same emoji as the app icon, rendered by the system.
      button.title = "🖥️"
      button.font = NSFont(name: "Apple Color Emoji", size: 13)
      button.toolTip = "MonitorPro"
      button.setAccessibilityLabel("MonitorPro")
    }
    menu.delegate = self
    statusItem.menu = menu

    installObservers()
    VirtualDisplayManager.shared.startSavedDisplays()

    // Apply immediately (a CLI may have just launched us so gamma survives),
    // then once more after the WindowServer settles.
    refreshAll()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
      self?.refreshAll()
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    VirtualDisplayManager.shared.unmirrorAll()
    GammaController.shared.restoreSession()
    SettingsStore.shared.saveNow()
  }

  private func installObservers() {
    let workspace = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
      observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        DisplayService.invalidateModes()
        self?.scheduleRefresh(delay: 1.5)
      })
    }

    observers.append(NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      DisplayService.invalidateModes()
      self?.scheduleRefresh(delay: 0.8)
    })

    observers.append(NotificationCenter.default.addObserver(
      forName: .monitorProDisplayChanged,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      DisplayService.invalidateModes()
      self?.scheduleRefresh(delay: 0.8)
    })

    // A CLI process saved new settings. Re-apply them here, because a gamma
    // table disappears as soon as the CLI exits.
    observers.append(DistributedNotificationCenter.default().addObserver(
      forName: SettingsStore.changedNotification,
      object: nil,
      queue: .main
    ) { [weak self] note in
      let sender = note.userInfo?["sender"] as? String
      guard sender != SettingsStore.shared.processToken else { return }
      SettingsStore.shared.reload()
      // The CLI wrote gamma in its own process and may have lost it on exit.
      GammaController.shared.invalidateCache()
      self?.scheduleRefresh(delay: 0.15)
    })

    CGDisplayRegisterReconfigurationCallback({ _, _, _ in
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: .monitorProDisplayChanged, object: nil)
      }
    }, nil)
  }

  // MARK: Refresh

  func scheduleRefresh(delay: Double = 0.6) {
    refreshWork?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.refreshAll() }
    refreshWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  func refreshAll() {
    let displays = DisplayService.online()
    HardwareBrightness.shared.prune(keeping: Set(displays.map { $0.prefsKey }))
    for display in displays {
      _ = DisplayController.apply(display, restoreIfNeutral: false)
    }
    controlPanel?.refresh()
  }

  // MARK: Menu

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    add(menu, "Control Panel…", action: #selector(openControls), key: ",")
    menu.addItem(.separator())

    let displays = DisplayService.online()
    if displays.isEmpty {
      let item = NSMenuItem(title: "No displays found", action: nil, keyEquivalent: "")
      item.isEnabled = false
      menu.addItem(item)
    } else {
      for display in displays {
        addDisplaySection(display, to: menu)
        menu.addItem(.separator())
      }
    }

    let virtualItem = NSMenuItem(title: "Virtual HiDPI displays", action: nil, keyEquivalent: "")
    virtualItem.image = NSImage(systemSymbolName: "rectangle.inset.filled", accessibilityDescription: nil)
    virtualItem.submenu = buildVirtualMenu()
    menu.addItem(virtualItem)

    menu.addItem(.separator())

    let loginItem = NSMenuItem(title: "Launch at login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
    loginItem.state = launchAtLoginEnabled() ? .on : .off
    loginItem.target = self
    menu.addItem(loginItem)

    add(menu, "Refresh", action: #selector(refreshNow))
    menu.addItem(.separator())
    add(menu, "Quit MonitorPro", action: #selector(NSApplication.terminate(_:)), key: "q")
  }

  private func add(_ menu: NSMenu, _ title: String, action: Selector, key: String = "") {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
    item.target = self
    menu.addItem(item)
  }

  private func header(_ title: String) -> NSMenuItem {
    let item = NSMenuItem()
    item.attributedTitle = NSAttributedString(
      string: title,
      attributes: [
        .font: NSFont.boldSystemFont(ofSize: 12),
        .foregroundColor: NSColor.headerTextColor,
      ]
    )
    item.isEnabled = false
    return item
  }

  private func addDisplaySection(_ display: DisplayInfo, to menu: NSMenu) {
    let stored = DisplayController.preparedSettings(for: display)

    menu.addItem(header(display.name))

    var info = display.currentSummary
    if display.isVirtual { info += " · virtual" }
    if let master = display.mirrorMaster { info += " · mirrors \(DisplayService.name(of: master))" }
    let infoItem = NSMenuItem(title: info, action: nil, keyEquivalent: "")
    infoItem.isEnabled = false
    menu.addItem(infoItem)

    let resolutionItem = NSMenuItem(title: "Resolution", action: nil, keyEquivalent: "")
    resolutionItem.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
    resolutionItem.submenu = buildResolutionMenu(for: display)
    menu.addItem(resolutionItem)

    let brightnessItem = NSMenuItem(
      title: "Brightness: \(Int((stored.brightness * 100).rounded()))%",
      action: nil,
      keyEquivalent: ""
    )
    brightnessItem.image = NSImage(systemSymbolName: "sun.max", accessibilityDescription: nil)
    brightnessItem.submenu = buildBrightnessMenu(for: display)
    menu.addItem(brightnessItem)

    let nightItem = NSMenuItem(title: "Night mode", action: #selector(toggleNight(_:)), keyEquivalent: "")
    nightItem.state = stored.nightEnabled ? .on : .off
    nightItem.image = NSImage(systemSymbolName: "moon.stars", accessibilityDescription: nil)
    nightItem.target = self
    nightItem.representedObject = display.prefsKey
    menu.addItem(nightItem)

    let nightAdjust = NSMenuItem(title: "Night filter layers", action: nil, keyEquivalent: "")
    nightAdjust.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
    nightAdjust.submenu = buildNightMenu(for: display)
    menu.addItem(nightAdjust)
  }

  private func buildResolutionMenu(for display: DisplayInfo) -> NSMenu {
    let menu = NSMenu()
    let groups = DisplayService.menuModes(display)
    let current = display.current

    func addModes(_ title: String, _ modes: [DisplayMode]) {
      guard !modes.isEmpty else { return }
      if !menu.items.isEmpty { menu.addItem(.separator()) }
      menu.addItem(header(title))
      for mode in modes {
        let item = NSMenuItem(title: mode.sizeLabel, action: #selector(selectMode(_:)), keyEquivalent: "")
        item.target = self
        item.state = mode.matches(current) ? .on : .off
        item.representedObject = ClosureAction { [weak self] in
          self?.selectMode(mode, for: display)
        }
        menu.addItem(item)
      }
    }

    // Favorites first: the sizes actually used on the 27" 4K panel.
    let favorites: [(Int, Int)] = [(3360, 1890), (3008, 1692), (2560, 1440), (2304, 1296)]
    let favoriteModes = favorites.compactMap { pair in
      DisplayService.mode(in: display, width: pair.0, height: pair.1, hiDPI: true)
    }
    addModes("★ Favorit (HiDPI)", favoriteModes)

    addModes("HiDPI (Retina scaling)", groups.hiDPI)
    addModes("Low resolution (non-HiDPI)", groups.low)

    menu.addItem(.separator())
    let custom = NSMenuItem(title: "Add custom virtual HiDPI…", action: #selector(showCustomVirtualDialog), keyEquivalent: "")
    custom.target = self
    menu.addItem(custom)

    return menu
  }

  private func buildBrightnessMenu(for display: DisplayInfo) -> NSMenu {
    let menu = NSMenu()
    let stored = DisplayController.preparedSettings(for: display)
    let hardware = HardwareBrightness.shared.method(for: display)

    let methodItem = NSMenuItem(
      title: hardware == .none ? "Software (gamma table)" : "Hardware (\(hardware.rawValue.uppercased()))",
      action: nil,
      keyEquivalent: ""
    )
    methodItem.isEnabled = false
    menu.addItem(methodItem)
    menu.addItem(.separator())

    // Quick nudges first; the underlying value is 1% granular.
    for delta in [-5, 5] {
      let title = delta < 0 ? "−5%" : "+5%"
      let item = NSMenuItem(title: title, action: #selector(adjustBrightness(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = ["key": display.prefsKey, "delta": delta] as NSDictionary
      menu.addItem(item)
    }

    menu.addItem(.separator())
    menu.addItem(header("Steps of 5%"))
    for preset in stride(from: 100, through: 5, by: -5) {
      let item = NSMenuItem(title: "\(preset)%", action: #selector(setBrightnessPreset(_:)), keyEquivalent: "")
      item.target = self
      item.state = abs(stored.brightness * 100 - Double(preset)) < 1 ? .on : .off
      item.representedObject = ["key": display.prefsKey, "value": preset] as NSDictionary
      menu.addItem(item)
    }

    menu.addItem(.separator())
    let fine = NSMenuItem(title: "Fine control in Control Panel…", action: #selector(openControls), keyEquivalent: "")
    fine.target = self
    menu.addItem(fine)

    return menu
  }

  private func buildNightMenu(for display: DisplayInfo) -> NSMenu {
    let menu = NSMenu()
    let stored = DisplayController.preparedSettings(for: display)

    let summary = NSMenuItem(
      title: "Night mode is \(stored.nightEnabled ? "on" : "off")",
      action: nil,
      keyEquivalent: ""
    )
    summary.isEnabled = false
    menu.addItem(summary)
    menu.addItem(.separator())

    let warmthLayer = NSMenuItem(title: "Warmth layer", action: #selector(toggleNightLayer(_:)), keyEquivalent: "")
    warmthLayer.target = self
    warmthLayer.state = stored.nightWarmthEnabled ? .on : .off
    warmthLayer.representedObject = ["key": display.prefsKey, "layer": "warmth"] as NSDictionary
    menu.addItem(warmthLayer)

    let dimLayer = NSMenuItem(title: "Dim layer", action: #selector(toggleNightLayer(_:)), keyEquivalent: "")
    dimLayer.target = self
    dimLayer.state = stored.nightDimEnabled ? .on : .off
    dimLayer.representedObject = ["key": display.prefsKey, "layer": "dim"] as NSDictionary
    menu.addItem(dimLayer)

    menu.addItem(.separator())

    func presetItem(_ title: String,
                    field: String,
                    value: Double,
                    checked: Bool) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: #selector(setNightValue(_:)), keyEquivalent: "")
      item.target = self
      item.state = checked ? .on : .off
      item.representedObject = ["key": display.prefsKey, "field": field, "value": value] as NSDictionary
      return item
    }

    let temperature = NSMenuItem(title: "Temperature: \(Int(stored.nightKelvin))K", action: nil, keyEquivalent: "")
    let temperatureMenu = NSMenu()
    for kelvin in [2000.0, 2500.0, 2700.0, 3000.0, 3400.0, 4000.0, 5000.0, 6500.0] {
      temperatureMenu.addItem(presetItem(
        "\(Int(kelvin))K",
        field: "kelvin",
        value: kelvin,
        checked: abs(stored.nightKelvin - kelvin) < 1
      ))
    }
    temperature.submenu = temperatureMenu
    menu.addItem(temperature)

    let strength = NSMenuItem(
      title: "Warmth strength: \(Int((stored.nightIntensity * 100).rounded()))%",
      action: nil,
      keyEquivalent: ""
    )
    let strengthMenu = NSMenu()
    for percent in [25.0, 40.0, 55.0, 70.0, 85.0, 100.0] {
      strengthMenu.addItem(presetItem(
        "\(Int(percent))%",
        field: "intensity",
        value: percent,
        checked: abs(stored.nightIntensity * 100 - percent) < 1
      ))
    }
    strength.submenu = strengthMenu
    menu.addItem(strength)

    let dim = NSMenuItem(
      title: "Dim amount: \(Int((stored.nightDim * 100).rounded()))%",
      action: nil,
      keyEquivalent: ""
    )
    let dimMenu = NSMenu()
    for percent in [100.0, 95.0, 90.0, 85.0, 80.0, 70.0, 60.0, 50.0, 40.0, 30.0] {
      dimMenu.addItem(presetItem(
        "\(Int(percent))%",
        field: "dim",
        value: percent,
        checked: abs(stored.nightDim * 100 - percent) < 1
      ))
    }
    dim.submenu = dimMenu
    menu.addItem(dim)

    menu.addItem(.separator())
    let fine = NSMenuItem(title: "Fine control in Control Panel…", action: #selector(openControls), keyEquivalent: "")
    fine.target = self
    menu.addItem(fine)

    return menu
  }

  private func buildVirtualMenu() -> NSMenu {
    let menu = NSMenu()

    let presets = NSMenuItem(title: "Create 2560×1440 HiDPI (27″)", action: #selector(createPresetVirtual), keyEquivalent: "")
    presets.target = self
    menu.addItem(presets)

    let large = NSMenuItem(title: "Create 3840×2160 HiDPI", action: #selector(createLargeVirtual), keyEquivalent: "")
    large.target = self
    menu.addItem(large)

    let custom = NSMenuItem(title: "Create custom…", action: #selector(showCustomVirtualDialog), keyEquivalent: "")
    custom.target = self
    menu.addItem(custom)

    let definitions = VirtualDisplayManager.shared.definitions
    if !definitions.isEmpty {
      menu.addItem(.separator())
      menu.addItem(header("Active"))
    }
    for definition in definitions {
      let active = VirtualDisplayManager.shared.activeDisplayID(for: definition.serial) != nil
      let title = "\(definition.name) — \(definition.width)×\(definition.height)\(definition.scale > 1 ? " HiDPI" : "")"
      let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      item.isEnabled = false
      item.state = active ? .on : .off
      menu.addItem(item)

      if active {
        let mirror = NSMenuItem(title: "Mirror main display to this", action: #selector(mirrorMainToVirtual(_:)), keyEquivalent: "")
        mirror.target = self
        mirror.representedObject = definition.serial
        menu.addItem(mirror)
      }
    }

    menu.addItem(.separator())
    let unmirror = NSMenuItem(title: "Unmirror physical displays", action: #selector(unmirrorPhysical), keyEquivalent: "")
    unmirror.target = self
    menu.addItem(unmirror)

    let discard = NSMenuItem(title: "Discard all virtual displays", action: #selector(discardVirtuals), keyEquivalent: "")
    discard.target = self
    menu.addItem(discard)

    return menu
  }

  // MARK: Actions

  @objc private func openControls() {
    if controlPanel == nil { controlPanel = ControlPanelController() }
    controlPanel?.show()
  }

  @objc private func refreshNow() {
    refreshAll()
  }

  private func selectMode(_ mode: DisplayMode, for display: DisplayInfo) {
    let error = DisplayService.setMode(mode.mode, for: display.id)
    if error != .success {
      showAlert("Could not change resolution", "CoreGraphics error \(error.rawValue).")
      return
    }
    // Mode changes reset the gamma table, so reapply brightness/warmth.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
      self?.refreshAll()
    }
  }

  @objc private func selectMode(_ sender: NSMenuItem) {
    (sender.representedObject as? ClosureAction)?.handler()
  }

  @objc private func setBrightnessPreset(_ sender: NSMenuItem) {
    guard let info = sender.representedObject as? NSDictionary,
          let key = info["key"] as? String,
          let value = info["value"] as? Int,
          let display = DisplayService.online().first(where: { $0.prefsKey == key }) else {
      return
    }
    var settings = DisplayController.preparedSettings(for: display)
    settings.brightness = Double(value) / 100
    SettingsStore.shared.set(settings, for: display)
    _ = DisplayController.apply(display, settings: settings)
    controlPanel?.refresh()
  }

  @objc private func toggleNight(_ sender: NSMenuItem) {
    guard let key = sender.representedObject as? String,
          let display = DisplayService.online().first(where: { $0.prefsKey == key }) else {
      return
    }
    var settings = DisplayController.preparedSettings(for: display)
    settings.nightEnabled.toggle()
    SettingsStore.shared.set(settings, for: display)
    _ = DisplayController.apply(display, settings: settings)
    controlPanel?.refresh()
  }

  @objc private func adjustBrightness(_ sender: NSMenuItem) {
    guard let info = sender.representedObject as? NSDictionary,
          let key = info["key"] as? String,
          let delta = info["delta"] as? Int,
          let display = DisplayService.online().first(where: { $0.prefsKey == key }) else {
      return
    }
    var settings = DisplayController.preparedSettings(for: display)
    let next = mpClamp((settings.brightness * 100 + Double(delta)).rounded(), 5, 100)
    settings.brightness = next / 100
    SettingsStore.shared.set(settings, for: display)
    _ = DisplayController.apply(display, settings: settings)
    controlPanel?.refresh()
  }

  @objc private func toggleNightLayer(_ sender: NSMenuItem) {
    guard let info = sender.representedObject as? NSDictionary,
          let key = info["key"] as? String,
          let layer = info["layer"] as? String,
          let display = DisplayService.online().first(where: { $0.prefsKey == key }) else {
      return
    }
    var settings = DisplayController.preparedSettings(for: display)
    switch layer {
    case "warmth": settings.nightWarmthEnabled.toggle()
    case "dim": settings.nightDimEnabled.toggle()
    default: return
    }
    SettingsStore.shared.set(settings, for: display)
    _ = DisplayController.apply(display, settings: settings)
    controlPanel?.refresh()
  }

  @objc private func setNightValue(_ sender: NSMenuItem) {
    guard let info = sender.representedObject as? NSDictionary,
          let key = info["key"] as? String,
          let field = info["field"] as? String,
          let raw = info["value"] as? Double,
          let display = DisplayService.online().first(where: { $0.prefsKey == key }) else {
      return
    }
    var settings = DisplayController.preparedSettings(for: display)
    switch field {
    case "kelvin": settings.nightKelvin = raw
    case "intensity": settings.nightIntensity = raw / 100
    case "dim": settings.nightDim = raw / 100
    default: return
    }
    SettingsStore.shared.set(settings, for: display)
    _ = DisplayController.apply(display, settings: settings)
    controlPanel?.refresh()
  }

  // MARK: Virtual displays

  private func makeVirtual(width: Int, height: Int, scale: Int, name: String, diagonal: Double = 27, mirror: String?) -> Bool {
    let definition = VirtualDisplayDefinition(
      name: name,
      width: width,
      height: height,
      scale: scale,
      refreshRate: 60,
      diagonalInches: diagonal,
      serial: UInt32.random(in: 1 ... UInt32.max),
      mirrorTarget: mirror
    )
    if VirtualDisplayManager.shared.create(definition) == nil {
      showAlert(
        "Could not create virtual display",
        "Requested \(width)×\(height) @\(scale)x. The HiDPI pixel size may exceed the 8192 px limit."
      )
      return false
    }
    return true
  }

  @objc private func createPresetVirtual() {
    _ = makeVirtual(width: 2560, height: 1440, scale: 2, name: "MonitorPro 2560×1440", mirror: nil)
  }

  @objc private func createLargeVirtual() {
    _ = makeVirtual(width: 3840, height: 2160, scale: 2, name: "MonitorPro 3840×2160", mirror: nil)
  }

  @objc private func showCustomVirtualDialog() {
    let alert = NSAlert()
    alert.alertStyle = .informational
    alert.messageText = "Create virtual HiDPI display"
    alert.informativeText = "Size is the logical (“looks like”) resolution. HiDPI renders it at 2× and macOS scales it down to your panel. Keep the pixel size (size × 2) at or below 8192."
    alert.addButton(withTitle: "Create")
    alert.addButton(withTitle: "Cancel")

    let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 148))

    let sizeLabel = NSTextField(labelWithString: "Resolution:")
    sizeLabel.frame = NSRect(x: 0, y: 112, width: 90, height: 20)
    accessory.addSubview(sizeLabel)
    let sizeField = NSTextField(frame: NSRect(x: 94, y: 108, width: 240, height: 24))
    sizeField.stringValue = "2560x1440"
    sizeField.placeholderString = "2560x1440"
    accessory.addSubview(sizeField)

    let diagonalLabel = NSTextField(labelWithString: "Panel size:")
    diagonalLabel.frame = NSRect(x: 0, y: 76, width: 90, height: 20)
    accessory.addSubview(diagonalLabel)
    let diagonalField = NSTextField(frame: NSRect(x: 94, y: 72, width: 80, height: 24))
    diagonalField.stringValue = "27"
    accessory.addSubview(diagonalField)
    let inchLabel = NSTextField(labelWithString: "inch")
    inchLabel.frame = NSRect(x: 180, y: 76, width: 40, height: 20)
    accessory.addSubview(inchLabel)

    let hiDPICheck = NSButton(checkboxWithTitle: "HiDPI (2× render)", target: nil, action: nil)
    hiDPICheck.frame = NSRect(x: 92, y: 42, width: 220, height: 22)
    hiDPICheck.state = .on
    accessory.addSubview(hiDPICheck)

    let mirrorPopup = NSPopUpButton(frame: NSRect(x: 94, y: 6, width: 240, height: 26), pullsDown: false)
    mirrorPopup.addItem(withTitle: "Do not mirror")
    var mirrorKeys: [String?] = [nil]
    for display in DisplayService.online() where !display.isVirtual {
      mirrorPopup.addItem(withTitle: "Mirror \(display.name) to it")
      mirrorKeys.append(display.prefsKey)
    }
    accessory.addSubview(mirrorPopup)

    let mirrorLabel = NSTextField(labelWithString: "After create:")
    mirrorLabel.frame = NSRect(x: 0, y: 10, width: 90, height: 20)
    accessory.addSubview(mirrorLabel)

    alert.accessoryView = accessory
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }

    let parts = sizeField.stringValue
      .lowercased()
      .replacingOccurrences(of: "×", with: "x")
      .replacingOccurrences(of: " ", with: "")
      .split(separator: "x")
      .compactMap { Int($0) }
    guard parts.count == 2, parts[0] >= 640, parts[1] >= 360 else {
      showAlert("Invalid resolution", "Enter the resolution as WIDTHxHEIGHT, for example 2560x1440.")
      return
    }
    let diagonal = Double(diagonalField.stringValue) ?? 27
    let scale = hiDPICheck.state == .on ? 2 : 1
    let mirror = mirrorPopup.indexOfSelectedItem >= 0 ? mirrorKeys[mirrorPopup.indexOfSelectedItem] : nil
    _ = makeVirtual(
      width: parts[0],
      height: parts[1],
      scale: scale,
      name: "MonitorPro \(parts[0])×\(parts[1])",
      diagonal: diagonal,
      mirror: mirror
    )
  }

  @objc private func mirrorMainToVirtual(_ sender: NSMenuItem) {
    guard let serial = sender.representedObject as? UInt32,
          let virtualID = VirtualDisplayManager.shared.activeDisplayID(for: serial),
          let physical = DisplayService.online().first(where: { !$0.isVirtual && $0.isMain })
            ?? DisplayService.online().first(where: { !$0.isVirtual }) else {
      showAlert("No physical display", "Could not find a physical display to mirror.")
      return
    }
    let error = DisplayService.mirror(display: physical.id, to: virtualID)
    if error != .success {
      showAlert("Could not mirror", "CoreGraphics error \(error.rawValue).")
      return
    }
    SettingsStore.shared.virtualDisplays = SettingsStore.shared.virtualDisplays.map {
      var definition = $0
      if definition.serial == serial { definition.mirrorTarget = physical.prefsKey }
      return definition
    }
  }

  @objc private func unmirrorPhysical() {
    VirtualDisplayManager.shared.unmirrorAll()
  }

  @objc private func discardVirtuals() {
    VirtualDisplayManager.shared.discardAll()
  }

  // MARK: Login item

  private func launchAtLoginEnabled() -> Bool {
    if #available(macOS 13.0, *) {
      return SMAppService.mainApp.status == .enabled
    }
    return false
  }

  @objc private func toggleLaunchAtLogin() {
    guard #available(macOS 13.0, *) else { return }
    do {
      if SMAppService.mainApp.status == .enabled {
        try SMAppService.mainApp.unregister()
      } else {
        try SMAppService.mainApp.register()
      }
    } catch {
      showAlert("Could not change login item", error.localizedDescription)
    }
  }

  // MARK: Helpers

  private func showAlert(_ message: String, _ details: String) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = message
    alert.informativeText = details
    alert.runModal()
  }
}

/// Global reference for the CG reconfiguration callback.
var monitorPro: AppDelegate?
