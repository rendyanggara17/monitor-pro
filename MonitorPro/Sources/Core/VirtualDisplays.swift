//
//  VirtualDisplays.swift
//  MonitorPro
//
//  Creates private CGVirtualDisplay "dummies" with arbitrary HiDPI modes.
//  The core trick is copied from BetterDummy: supply logical modes and set
//  hiDPI=1 so macOS renders them at 2× and downscales to the panel.
//
//  A virtual display lives as long as this process. To use it as extra
//  desktop space with Retina sharpness on a 4K panel, mirror the physical
//  display *to* the virtual display (the virtual display is the master).
//

import Cocoa
import CoreGraphics

final class VirtualDisplayManager {
  static let shared = VirtualDisplayManager()

  private var active: [UInt32: CGVirtualDisplay] = [:]
  private var activeIDs: [UInt32: CGDirectDisplayID] = [:]
  private let store = SettingsStore.shared

  var definitions: [VirtualDisplayDefinition] { store.virtualDisplays }

  func activeDisplayID(for serial: UInt32) -> CGDirectDisplayID? {
    activeIDs[serial]
  }

  // MARK: Lifecycle

  func startSavedDisplays() {
    for definition in store.virtualDisplays {
      _ = create(definition, persist: false, scheduleMirror: true)
    }
  }

  @discardableResult
  func create(_ definition: VirtualDisplayDefinition,
              persist: Bool = true,
              scheduleMirror: Bool = true) -> CGDirectDisplayID? {
    guard definition.width >= 640, definition.height >= 360,
          definition.scale == 1 || definition.scale == 2 else {
      return nil
    }
    let maxPixelsWide = definition.width * definition.scale
    let maxPixelsHigh = definition.height * definition.scale
    guard maxPixelsWide <= 8192, maxPixelsHigh <= 8192 else { return nil }

    guard let descriptor = CGVirtualDisplayDescriptor() else { return nil }
    descriptor.queue = DispatchQueue.global(qos: .userInteractive)
    descriptor.name = definition.name
    descriptor.whitePoint = CGPoint(x: 0.950, y: 1.000)
    descriptor.redPrimary = CGPoint(x: 0.454, y: 0.242)
    descriptor.greenPrimary = CGPoint(x: 0.353, y: 0.674)
    descriptor.bluePrimary = CGPoint(x: 0.157, y: 0.084)
    descriptor.maxPixelsWide = UInt32(maxPixelsWide)
    descriptor.maxPixelsHigh = UInt32(maxPixelsHigh)
    let diagonalMM = definition.diagonalInches * 25.4
    let diagonalPixels = hypot(Double(definition.width), Double(definition.height))
    let unit = diagonalMM / diagonalPixels
    descriptor.sizeInMillimeters = CGSize(
      width: Double(definition.width) * unit,
      height: Double(definition.height) * unit
    )
    descriptor.serialNum = definition.serial
    descriptor.productID = UInt32(min(definition.width - 1, 255) * 256 + min(definition.height - 1, 255))
    descriptor.vendorID = DisplayService.virtualVendorID

    guard let display = CGVirtualDisplay(descriptor: descriptor) else { return nil }

    var modes: [CGVirtualDisplayMode] = []
    let aspect = Double(definition.width) / Double(definition.height)
    var widths = Set<Int>([definition.width])
    for candidate in [1280, 1440, 1600, 1680, 1792, 1920, 2048, 2304, 2560, 2880, 3008, 3200, 3360, 3456, 3840, 4096, 5120]
    where candidate <= definition.width {
      widths.insert(candidate)
    }
    for width in widths.sorted() {
      let height = max(720, Int((Double(width) / aspect).rounded()))
      if let mode = CGVirtualDisplayMode(
        width: UInt32(width),
        height: UInt32(height),
        refreshRate: definition.refreshRate
      ) {
        modes.append(mode)
      }
    }

    guard let settings = CGVirtualDisplaySettings() else { return nil }
    settings.hiDPI = definition.scale > 1 ? 1 : 0
    settings.modes = modes
    guard display.applySettings(settings) else { return nil }

    let displayID = display.displayID
    active[definition.serial] = display
    activeIDs[definition.serial] = displayID

    if persist, !store.virtualDisplays.contains(where: { $0.serial == definition.serial }) {
      store.virtualDisplays.append(definition)
      store.saveNow()
    }

    selectRequestedMode(displayID: displayID, definition: definition)
    if scheduleMirror, definition.mirrorTarget != nil {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
        self?.applyMirror(for: definition, virtualDisplayID: displayID)
      }
    }
    return displayID
  }

  private func selectRequestedMode(displayID: CGDirectDisplayID, definition: VirtualDisplayDefinition) {
    func attempt() {
      let candidates = DisplayService.readModes(displayID).filter {
        $0.width == definition.width && $0.height == definition.height
      }
      let hiDPI = definition.scale > 1
      let mode = candidates.first(where: { $0.isHiDPI == hiDPI }) ?? candidates.first
      if let mode {
        _ = DisplayService.setMode(mode.mode, for: displayID)
      }
    }
    attempt()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: attempt)
  }

  func applyMirror(for definition: VirtualDisplayDefinition, virtualDisplayID: CGDirectDisplayID? = nil) {
    guard let targetKey = definition.mirrorTarget,
          let virtualID = virtualDisplayID ?? activeIDs[definition.serial],
          let target = DisplayService.online().first(where: { $0.prefsKey == targetKey }) else {
      return
    }
    let error = DisplayService.mirror(display: target.id, to: virtualID)
    if error != .success {
      NSLog("[MonitorPro] Mirror failed (\(error.rawValue)): \(target.name) -> virtual \(virtualID)")
    }
  }

  func remove(serial: UInt32) {
    if let id = activeIDs[serial] {
      unmirrorDisplaysMirroring(virtualID: id)
    }
    activeIDs[serial] = nil
    active[serial] = nil
    store.virtualDisplays.removeAll { $0.serial == serial }
    store.saveNow()
  }

  func discardAll() {
    for id in activeIDs.values {
      unmirrorDisplaysMirroring(virtualID: id)
    }
    active.removeAll()
    activeIDs.removeAll()
    store.virtualDisplays = []
    store.saveNow()
  }

  /// Called before quitting: detach the physical displays so their own mode
  /// and scaling are restored before the virtual displays disappear.
  func unmirrorAll() {
    for id in activeIDs.values {
      unmirrorDisplaysMirroring(virtualID: id)
    }
  }

  private func unmirrorDisplaysMirroring(virtualID: CGDirectDisplayID) {
    for display in DisplayService.online() where display.mirrorMaster == virtualID {
      _ = DisplayService.unmirror(display: display.id)
    }
  }
}
