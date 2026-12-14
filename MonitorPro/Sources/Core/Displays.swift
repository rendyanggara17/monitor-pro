//
//  Displays.swift
//  MonitorPro
//
//  Display enumeration, mode listing and mode/mirror switching using public
//  CoreGraphics APIs. Only the virtual-display creation needs private APIs.
//

import Cocoa
import CoreGraphics

struct DisplayMode {
  let mode: CGDisplayMode

  var width: Int { mode.width }
  var height: Int { mode.height }
  var pixelWidth: Int { mode.pixelWidth }
  var pixelHeight: Int { mode.pixelHeight }
  var refreshRate: Double { mode.refreshRate }
  var isHiDPI: Bool { mode.pixelWidth > mode.width }

  var sizeLabel: String { "\(width)×\(height)" }

  func matches(_ other: DisplayMode?) -> Bool {
    guard let other else { return false }
    return width == other.width && height == other.height &&
      pixelWidth == other.pixelWidth && pixelHeight == other.pixelHeight &&
      abs(refreshRate - other.refreshRate) < 0.5
  }
}

struct DisplayInfo {
  let id: CGDirectDisplayID
  let name: String
  let isBuiltin: Bool
  let isMain: Bool
  let isVirtual: Bool
  let vendor: UInt32
  let model: UInt32
  let serial: UInt32
  let screenMillimeters: CGSize
  let current: DisplayMode?

  /// Stable key used for persisted settings. Deliberately excludes the display
  /// name: macOS renames a display while it is mirrored ("Display 1"), which
  /// used to orphan the saved settings. Virtual displays carry a random serial.
  var prefsKey: String {
    let serialPart = serial != 0 ? String(serial) : "noserial"
    return "\(vendor)|\(model)|\(serialPart)"
  }

  var currentSummary: String {
    guard let current else { return "Unknown mode" }
    var text = "\(current.sizeLabel) \(current.isHiDPI ? "HiDPI" : "low-res")"
    if let ppi = physicalPPI {
      text += " · \(Int(ppi.rounded())) ppi"
    }
    return text
  }

  /// Physical panel density, computed from the largest non-HiDPI mode and the
  /// EDID screen size. This is what people mean by "163 ppi / 220 ppi" — no
  /// software can change it, only the rendering scale can.
  ///
  /// Only called by menu/list code, so the mode list stays lazy elsewhere.
  var physicalPPI: Double? {
    guard screenMillimeters.width > 1, screenMillimeters.height > 1 else { return nil }
    let modes = DisplayService.modes(for: id)
    guard let native = modes.filter({ !$0.isHiDPI && $0.width >= 640 })
      .max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
    let diagonalPixels = hypot(Double(native.width), Double(native.height))
    let diagonalMM = hypot(Double(screenMillimeters.width), Double(screenMillimeters.height))
    guard diagonalMM > 1 else { return nil }
    return diagonalPixels / (diagonalMM / 25.4)
  }

  var isMirrored: Bool { CGDisplayIsInMirrorSet(id) != 0 }

  var mirrorMaster: CGDirectDisplayID? {
    guard isMirrored else { return nil }
    let master = CGDisplayMirrorsDisplay(id)
    return master == 0 || master == id ? nil : master
  }
}

enum DisplayService {
  static let virtualVendorID: UInt32 = 0xF0F0

  /// Display modes are only fetched when menu/list code asks for them, and are
  /// cached until the display configuration changes. This keeps refreshAll()
  /// (wake, reconfiguration, CLI apply) free of mode enumeration.
  private static var modeCache: [CGDirectDisplayID: [DisplayMode]] = [:]
  private static let modeLock = NSLock()

  static func modes(for id: CGDirectDisplayID) -> [DisplayMode] {
    modeLock.lock()
    if let cached = modeCache[id] {
      modeLock.unlock()
      return cached
    }
    modeLock.unlock()

    let modes = readModes(id)

    modeLock.lock()
    modeCache[id] = modes
    modeLock.unlock()
    return modes
  }

  static func invalidateModes() {
    modeLock.lock()
    modeCache.removeAll(keepingCapacity: true)
    modeLock.unlock()
    /// A mode change / reconfiguration also resets the gamma table.
    GammaController.shared.invalidateCache()
  }

  // MARK: Enumeration

  static func online() -> [DisplayInfo] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return [] }

    let screens = NSScreen.screens
    var result: [DisplayInfo] = []
    for id in ids where id != 0 {
      let screen = screens.first { screenID($0) == id }
      let vendor = CGDisplayVendorNumber(id)
      let name = screen?.localizedName ?? "Display \(id)"
      let current = CGDisplayCopyDisplayMode(id).map { DisplayMode(mode: $0) }
      result.append(DisplayInfo(
        id: id,
        name: name,
        isBuiltin: CGDisplayIsBuiltin(id) != 0,
        isMain: CGDisplayIsMain(id) != 0,
        isVirtual: vendor == virtualVendorID,
        vendor: vendor,
        model: CGDisplayModelNumber(id),
        serial: CGDisplaySerialNumber(id),
        screenMillimeters: CGDisplayScreenSize(id),
        current: current
      ))
    }
    return result
  }

  static func screenID(_ screen: NSScreen) -> CGDirectDisplayID? {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
  }

  // MARK: Modes

  /// Includes HiDPI modes. By default CoreGraphics hides HiDPI modes that
  /// duplicate low-resolution ones — the option below reveals them.
  static func readModes(_ id: CGDirectDisplayID) -> [DisplayMode] {
    let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
    guard let raw = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else {
      return []
    }
    var seen = Set<String>()
    var modes: [DisplayMode] = []
    for mode in raw {
      let key = "\(mode.width)x\(mode.height)x\(mode.pixelWidth)x\(mode.pixelHeight)@\(Int(mode.refreshRate.rounded()))"
      if seen.insert(key).inserted {
        modes.append(DisplayMode(mode: mode))
      }
    }
    return modes.sorted { a, b in
      if a.isHiDPI != b.isHiDPI { return a.isHiDPI && !b.isHiDPI }
      if a.width != b.width { return a.width < b.width }
      if a.height != b.height { return a.height < b.height }
      return a.refreshRate < b.refreshRate
    }
  }

  /// Modes that are useful in a menu (no duplicates at 30Hz, no tiny modes).
  static func menuModes(_ display: DisplayInfo) -> (hiDPI: [DisplayMode], low: [DisplayMode]) {
    let allModes = modes(for: display.id)
    let nativeWidth = allModes.filter { !$0.isHiDPI }
      .max(by: { $0.width < $1.width })?.width ?? 10000
    let current = display.current

    func filtered(_ hiDPI: Bool) -> [DisplayMode] {
      var seenWidth = Set<Int>()
      var out: [DisplayMode] = []
      for mode in allModes where mode.isHiDPI == hiDPI && mode.height >= 720 && mode.width >= 1280 && mode.refreshRate >= 59 {
        // Prefer the first (smallest refresh >= 59, usually 60Hz) per logical width.
        if seenWidth.contains(mode.width) { continue }
        if !hiDPI && mode.width > nativeWidth { continue }
        seenWidth.insert(mode.width)
        out.append(mode)
      }
      if let current, current.isHiDPI == hiDPI, !out.contains(where: { $0.matches(current) }) {
        out.append(current)
        out.sort { $0.width < $1.width }
      }
      return out
    }

    return (filtered(true), filtered(false))
  }

  static func mode(in display: DisplayInfo,
                   width: Int,
                   height: Int,
                   hiDPI: Bool,
                   refresh: Double = 60) -> DisplayMode? {
    let candidates = modes(for: display.id).filter {
      $0.width == width && $0.height == height && $0.isHiDPI == hiDPI
    }
    return candidates.min {
      abs($0.refreshRate - refresh) < abs($1.refreshRate - refresh)
    }
  }

  // MARK: Switching

  @discardableResult
  static func setMode(_ mode: CGDisplayMode,
                      for id: CGDirectDisplayID,
                      permanent: Bool = true) -> CGError {
    var config: CGDisplayConfigRef?
    var error = CGBeginDisplayConfiguration(&config)
    guard error == .success, let config else { return error }

    error = CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
    guard error == .success else {
      CGCancelDisplayConfiguration(config)
      return error
    }
    let result = CGCompleteDisplayConfiguration(config, permanent ? .permanently : .forSession)
    if result == .success { invalidateModes() }
    return result
  }

  @discardableResult
  static func mirror(display id: CGDirectDisplayID,
                     to master: CGDirectDisplayID,
                     permanent: Bool = true) -> CGError {
    var config: CGDisplayConfigRef?
    var error = CGBeginDisplayConfiguration(&config)
    guard error == .success, let config else { return error }

    error = CGConfigureDisplayMirrorOfDisplay(config, id, master)
    guard error == .success else {
      CGCancelDisplayConfiguration(config)
      return error
    }
    let result = CGCompleteDisplayConfiguration(config, permanent ? .permanently : .forSession)
    if result == .success { invalidateModes() }
    return result
  }

  @discardableResult
  static func unmirror(display id: CGDirectDisplayID, permanent: Bool = true) -> CGError {
    var config: CGDisplayConfigRef?
    var error = CGBeginDisplayConfiguration(&config)
    guard error == .success, let config else { return error }

    error = CGConfigureDisplayMirrorOfDisplay(config, id, kCGNullDirectDisplay)
    guard error == .success else {
      CGCancelDisplayConfiguration(config)
      return error
    }
    let result = CGCompleteDisplayConfiguration(config, permanent ? .permanently : .forSession)
    if result == .success { invalidateModes() }
    return result
  }

  static func name(of id: CGDirectDisplayID) -> String {
    online().first { $0.id == id }?.name ?? "Display \(id)"
  }
}
