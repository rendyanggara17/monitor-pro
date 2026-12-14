//
//  ControlsWindow.swift
//  MonitorPro
//
//  Small AppKit control panel with per-display sliders. Kept dependency-free
//  (no SwiftUI) so it builds with the Command Line Tools.
//

import Cocoa

final class FlippedView: NSView {
  override var isFlipped: Bool { true }
}

final class ClosureSlider: NSSlider {
  var onChange: ((Double) -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    target = self
    action = #selector(fire)
    isContinuous = true
    controlSize = .small
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    target = self
    action = #selector(fire)
    isContinuous = true
    controlSize = .small
  }

  convenience init(value: Double, minimum: Double, maximum: Double) {
    self.init(frame: .zero)
    minValue = minimum
    maxValue = maximum
    doubleValue = value
  }

  @objc private func fire() {
    onChange?(doubleValue)
  }
}

final class ClosureCheckbox: NSButton {
  var onToggle: ((Bool) -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setButtonType(.switch)
    target = self
    action = #selector(fire)
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    target = self
    action = #selector(fire)
  }

  convenience init(title: String, checked: Bool) {
    self.init(frame: .zero)
    self.title = title
    state = checked ? .on : .off
    font = .systemFont(ofSize: 12)
  }

  @objc private func fire() {
    onToggle?(state == .on)
  }
}

final class ClosureButton: NSButton {
  var onAction: (() -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    target = self
    action = #selector(fire)
    bezelStyle = .rounded
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    target = self
    action = #selector(fire)
  }

  @objc private func fire() {
    onAction?()
  }
}

final class ControlPanelController: NSObject {
  private var panel: NSPanel?
  private weak var stack: NSStackView?

  func show() {
    if panel == nil { buildPanel() }
    rebuild()
    panel?.center()
    panel?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func refresh() {
    guard let panel, panel.isVisible else { return }
    rebuild()
  }

  private func buildPanel() {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 620),
      styleMask: [.titled, .closable, .utilityWindow],
      backing: .buffered,
      defer: false
    )
    panel.title = "MonitorPro"
    panel.isFloatingPanel = true
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false

    let document = FlippedView()
    document.translatesAutoresizingMaskIntoConstraints = false
    scroll.documentView = document

    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(stack)

    NSLayoutConstraint.activate([
      document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
      document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
      document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
      stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 18),
      stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -18),
      stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
      stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -18),
    ])

    panel.contentView = scroll
    self.panel = panel
    self.stack = stack
  }

  private func rebuild() {
    guard let stack else { return }
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }

    let title = NSTextField(labelWithString: "Display controls")
    title.font = .boldSystemFont(ofSize: 15)
    stack.addArrangedSubview(title)

    let subtitle = NSTextField(labelWithString: "Hardware backlight when available; otherwise gamma dimming. Night mode has two independent layers: warmth and dim.")
    subtitle.font = .systemFont(ofSize: 11)
    subtitle.textColor = .secondaryLabelColor
    subtitle.lineBreakMode = .byWordWrapping
    subtitle.maximumNumberOfLines = 2
    subtitle.widthAnchor.constraint(equalToConstant: 392).isActive = true
    stack.addArrangedSubview(subtitle)

    if GammaController.shared.isGammaBlockedByBetterDisplay() {
      let warning = NSTextField(labelWithString: "⚠ BetterDisplay / f.lux is running — it can overwrite night mode. Quit it, then run “gamma recapture” in the CLI.")
      warning.font = .systemFont(ofSize: 11)
      warning.textColor = .systemOrange
      warning.lineBreakMode = .byWordWrapping
      warning.maximumNumberOfLines = 2
      warning.widthAnchor.constraint(equalToConstant: 392).isActive = true
      stack.addArrangedSubview(warning)
    }

    stack.addArrangedSubview(separator())

    let displays = DisplayService.online()
    if displays.isEmpty {
      let empty = NSTextField(labelWithString: "No displays found.")
      empty.textColor = .secondaryLabelColor
      stack.addArrangedSubview(empty)
      return
    }

    for (index, display) in displays.enumerated() {
      addDisplay(display, to: stack)
      if index < displays.count - 1 {
        stack.addArrangedSubview(separator())
      }
    }
  }

  private func addDisplay(_ display: DisplayInfo, to stack: NSStackView) {
    var settings = DisplayController.preparedSettings(for: display)
    let hardware = HardwareBrightness.shared.method(for: display)

    let name = NSTextField(labelWithString: display.name)
    name.font = .boldSystemFont(ofSize: 13)
    stack.addArrangedSubview(name)

    var infoText = display.currentSummary
    infoText += hardware == .none ? " · brightness: gamma" : " · brightness: \(hardware.rawValue.uppercased())"
    if display.isVirtual { infoText += " · virtual" }
    let info = NSTextField(labelWithString: infoText)
    info.font = .systemFont(ofSize: 11)
    info.textColor = .secondaryLabelColor
    stack.addArrangedSubview(info)

    // Brightness
    let brightnessValue = NSTextField(labelWithString: "\(Int((settings.brightness * 100).rounded()))%")
    let brightnessSlider = ClosureSlider(
      value: settings.brightness * 100,
      minimum: 5,
      maximum: 100
    )
    brightnessSlider.isContinuous = false
    brightnessSlider.numberOfTickMarks = 20
    brightnessSlider.allowsTickMarkValuesOnly = false
    brightnessSlider.tickMarkPosition = .below
    brightnessSlider.onChange = { value in
      let percent = value.rounded()
      brightnessValue.stringValue = "\(Int(percent))%"
      settings.brightness = percent / 100
      SettingsStore.shared.set(settings, for: display)
      _ = DisplayController.apply(display, settings: settings)
    }
    addRow(to: stack, title: "Brightness", control: brightnessSlider, value: brightnessValue)

    let hardwareCheck = ClosureCheckbox(
      title: hardware == .none ? "Hardware brightness unavailable" : "Use hardware brightness",
      checked: hardware != .none && settings.useHardwareBrightness
    )
    hardwareCheck.isEnabled = hardware != .none
    hardwareCheck.onToggle = { [weak self] enabled in
      settings.useHardwareBrightness = enabled
      SettingsStore.shared.set(settings, for: display)
      _ = DisplayController.apply(display, settings: settings, restoreIfNeutral: true)
      self?.refresh()
    }
    stack.addArrangedSubview(hardwareCheck)

    // Night mode
    let nightCheck = ClosureCheckbox(title: "Night mode (master)", checked: settings.nightEnabled)
    nightCheck.onToggle = { [weak self] enabled in
      settings.nightEnabled = enabled
      SettingsStore.shared.set(settings, for: display)
      _ = DisplayController.apply(display, settings: settings, restoreIfNeutral: true)
      DispatchQueue.main.async { self?.refresh() }
    }
    stack.addArrangedSubview(nightCheck)

    let warmthLayerCheck = ClosureCheckbox(
      title: "Warmth layer",
      checked: settings.nightWarmthEnabled
    )
    warmthLayerCheck.onToggle = { [weak self] enabled in
      settings.nightWarmthEnabled = enabled
      SettingsStore.shared.set(settings, for: display)
      _ = DisplayController.apply(display, settings: settings, restoreIfNeutral: true)
      DispatchQueue.main.async { self?.refresh() }
    }

    let dimLayerCheck = ClosureCheckbox(
      title: "Dim layer",
      checked: settings.nightDimEnabled
    )
    dimLayerCheck.onToggle = { [weak self] enabled in
      settings.nightDimEnabled = enabled
      SettingsStore.shared.set(settings, for: display)
      _ = DisplayController.apply(display, settings: settings, restoreIfNeutral: true)
      DispatchQueue.main.async { self?.refresh() }
    }

    let layersRow = NSStackView(views: [warmthLayerCheck, dimLayerCheck])
    layersRow.orientation = .horizontal
    layersRow.alignment = .centerY
    layersRow.spacing = 16
    layersRow.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
    stack.addArrangedSubview(layersRow)

    let warmthOn = settings.nightEnabled && settings.nightWarmthEnabled
    let warmthValue = NSTextField(labelWithString: "\(Int(settings.nightKelvin))K")
    let warmthSlider = ClosureSlider(value: settings.nightKelvin, minimum: 2000, maximum: 6500)
    warmthSlider.isEnabled = warmthOn
    warmthSlider.onChange = { value in
      warmthValue.stringValue = "\(Int(value.rounded()))K"
      settings.nightKelvin = value.rounded()
      SettingsStore.shared.set(settings, for: display)
      _ = DisplayController.apply(display, settings: settings)
    }
    addRow(to: stack, title: "Warmth", control: warmthSlider, value: warmthValue)

    let intensityValue = NSTextField(labelWithString: "\(Int((settings.nightIntensity * 100).rounded()))%")
    let intensitySlider = ClosureSlider(value: settings.nightIntensity * 100, minimum: 0, maximum: 100)
    intensitySlider.isEnabled = warmthOn
    intensitySlider.onChange = { value in
      intensityValue.stringValue = "\(Int(value.rounded()))%"
      settings.nightIntensity = value.rounded() / 100
      SettingsStore.shared.set(settings, for: display)
      _ = DisplayController.apply(display, settings: settings)
    }
    addRow(to: stack, title: "Warmth strength", control: intensitySlider, value: intensityValue)

    let dimOn = settings.nightEnabled && settings.nightDimEnabled
    let dimValue = NSTextField(labelWithString: "\(Int((settings.nightDim * 100).rounded()))%")
    let dimSlider = ClosureSlider(value: settings.nightDim * 100, minimum: 30, maximum: 100)
    dimSlider.isEnabled = dimOn
    dimSlider.onChange = { value in
      dimValue.stringValue = "\(Int(value.rounded()))%"
      settings.nightDim = value.rounded() / 100
      SettingsStore.shared.set(settings, for: display)
      _ = DisplayController.apply(display, settings: settings)
    }
    addRow(to: stack, title: "Dim amount", control: dimSlider, value: dimValue)

    let reset = ClosureButton(frame: .zero)
    reset.title = "Reset night & color"
    reset.font = .systemFont(ofSize: 12)
    reset.onAction = { [weak self] in
      SettingsStore.shared.removeSettings(for: display)
      settings = DisplayController.preparedSettings(for: display)
      _ = DisplayController.apply(display, settings: settings, restoreIfNeutral: true)
      self?.refresh()
    }
    stack.addArrangedSubview(reset)
  }

  // MARK: Layout helpers

  private func addRow(to stack: NSStackView,
                      title: String,
                      control: NSView,
                      value: NSTextField) {
    let label = NSTextField(labelWithString: title)
    label.font = .systemFont(ofSize: 12)
    label.textColor = .secondaryLabelColor
    label.widthAnchor.constraint(equalToConstant: 104).isActive = true

    control.widthAnchor.constraint(equalToConstant: 194).isActive = true

    value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    value.alignment = .right
    value.widthAnchor.constraint(equalToConstant: 64).isActive = true

    let row = NSStackView(views: [label, control, value])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 10
    row.widthAnchor.constraint(equalToConstant: 392).isActive = true
    stack.addArrangedSubview(row)
  }

  private func separator() -> NSBox {
    let box = NSBox()
    box.boxType = .separator
    box.translatesAutoresizingMaskIntoConstraints = false
    box.widthAnchor.constraint(equalToConstant: 392).isActive = true
    return box
  }
}
