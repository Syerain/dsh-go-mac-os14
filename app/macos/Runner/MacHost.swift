import ApplicationServices
import Cocoa
import CoreGraphics
import FlutterMacOS
import QuartzCore

/// 窗口版式：自适应 Mac 布局，或手机竖屏。
enum MacWindowMode: String {
  case adaptive
  case phone
}

/// macOS 平台层的主入口：窗口、菜单、深链，以及几个轻量通道。
///
/// 原版里这些由 Kotlin 提供（`dsh/app`、`dsh/links`、`dsh/shortcuts` …）。Mac 上没有
/// Android 的 Activity/Intent，于是这里换成 NSWindow / NSMenu / NSAppleEvent。
final class MacHost: NSObject {
  static let shared = MacHost()

  private static let modeKey = "dsh.windowMode"

  private weak var window: NSWindow?
  private var windowChannel: FlutterMethodChannel?
  private var windowEvents: FlutterEventChannel?
  private var linkChannel: FlutterMethodChannel?
  private var eventSink: FlutterEventSink?

  private var pendingLinks: [String] = []
  private var linksReady = false

  private(set) var mode: MacWindowMode = .adaptive
  private var adaptiveFrame: NSRect?
  private var phoneMenuItem: NSMenuItem?

  // MARK: - 生命周期

  /// 由 MainFlutterWindow 在创建 FlutterViewController 之后调用。
  func attach(window: NSWindow, controller: FlutterViewController) {
    self.window = window
    let messenger = controller.engine.binaryMessenger

    let appChannel = FlutterMethodChannel(name: "dsh/app", binaryMessenger: messenger)
    appChannel.setMethodCallHandler { [weak self] call, result in
      self?.handleApp(call, result: result)
    }

    window.isMovableByWindowBackground = false
    applyChrome(for: mode)
    windowChannel = FlutterMethodChannel(name: "dsh/window", binaryMessenger: messenger)
    windowChannel?.setMethodCallHandler { [weak self] call, result in
      self?.handleWindow(call, result: result)
    }
    windowEvents = FlutterEventChannel(name: "dsh/window/events", binaryMessenger: messenger)
    windowEvents?.setStreamHandler(WindowStreamHandler(host: self))

    linkChannel = FlutterMethodChannel(name: "dsh/links", binaryMessenger: messenger)
    linkChannel?.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "ready":
        self.linksReady = true
        let held = self.pendingLinks
        self.pendingLinks.removeAll()
        result(true)
        for uri in held { self.deliver(uri: uri) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    MacNotify.shared.attach(messenger: messenger)
    MacFiles.shared.attach(messenger: messenger)
    MacVoice.shared.attach(messenger: messenger)
    MacPetOverlay.shared.attach(messenger: messenger)
    MacStubs.attach(messenger: messenger)
    MacPeekaboo.shared.attach(messenger: messenger)

    mode = MacWindowMode(rawValue: UserDefaults.standard.string(forKey: Self.modeKey) ?? "") ?? .adaptive
    DispatchQueue.main.async { [weak self] in
      self?.applyMode(self?.mode ?? .adaptive, persist: false)
    }
  }

  // MARK: - 通道

  private func handleApp(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getTimeZoneId":
      result(TimeZone.current.identifier)
    case "bringToFront":
      NSApp.activate(ignoringOtherApps: true)
      window?.makeKeyAndOrderFront(nil)
      result(nil)
    case "osVersion":
      result(ProcessInfo.processInfo.operatingSystemVersionString)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleWindow(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getMode":
      result(mode.rawValue)
    case "setMode":
      guard let args = call.arguments as? [String: Any],
            let raw = args["mode"] as? String,
            let next = MacWindowMode(rawValue: raw) else {
        return result(FlutterError(code: "bad_mode", message: nil, details: nil))
      }
      applyMode(next, persist: true)
      result(nil)
    case "showAbout":
      NSApp.orderFrontStandardAboutPanel(nil)
      result(nil)
    case "toggleFullScreen":
      window?.toggleFullScreen(nil)
      result(nil)
    case "drag":
      if let event = NSApp.currentEvent {
        window?.performDrag(with: event)
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - 版式

  /// 自适应：内容铺满、标题隐藏，顶栏和交通灯合成一条。
  /// 竖屏：恢复系统标题栏占位（标题仍隐藏），任何内容都不会压到交通灯。
  private func applyChrome(for mode: MacWindowMode) {
    guard let window else { return }
    window.titleVisibility = .hidden
    window.backgroundColor = .windowBackgroundColor
    if mode == .phone {
      // 系统标题栏占位且不透明：交通灯不会压到内容，也不会透出桌面。
      window.styleMask.remove(.fullSizeContentView)
      window.titlebarAppearsTransparent = false
    } else {
      window.styleMask.insert(.fullSizeContentView)
      window.titlebarAppearsTransparent = true
    }
  }

  func applyMode(_ next: MacWindowMode, persist: Bool) {
    guard let window else {
      mode = next
      return
    }
    if next == mode, persist == false {
      // 首次启动：按存的版式摆窗口。
    }
    if mode == .adaptive && next == .phone {
      adaptiveFrame = window.frame
    }
    mode = next
    if persist {
      UserDefaults.standard.set(next.rawValue, forKey: Self.modeKey)
    }
    applyChrome(for: next)
    phoneMenuItem?.state = next == .phone ? .on : .off
    emit(["type": "mode", "mode": next.rawValue])

    switch next {
    case .phone:
      window.minSize = NSSize(width: 380, height: 600)
      window.maxSize = NSSize(width: 620, height: 1600)
      let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
      let height = min(900, visible.height - 80)
      var frame = window.frame
      frame.size = NSSize(width: 440, height: height)
      frame.origin = NSPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2)
      window.setFrame(frame, display: true, animate: true)
    case .adaptive:
      window.minSize = NSSize(width: 860, height: 620)
      window.maxSize = NSSize(width: 10000, height: 10000)
      if let stored = adaptiveFrame, stored.width >= 860, stored.height >= 620 {
        window.setFrame(stored, display: true, animate: true)
      } else {
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let width = min(1180, visible.width - 80)
        let height = min(820, visible.height - 80)
        let frame = NSRect(
          x: visible.midX - width / 2,
          y: visible.midY - height / 2,
          width: width,
          height: height
        )
        window.setFrame(frame, display: true, animate: true)
      }
    }
  }

  private func emit(_ event: [String: Any]) {
    eventSink?(event)
  }

  fileprivate func setSink(_ sink: FlutterEventSink?) {
    eventSink = sink
    if sink != nil {
      sink?(["type": "mode", "mode": mode.rawValue])
    }
  }

  // MARK: - 深链

  /// `dshgo://…`，或 Finder 里用本 App 打开的文件。
  func deliver(uri: String) {
    if linksReady, let channel = linkChannel {
      channel.invokeMethod("link", arguments: ["uri": uri])
    } else {
      pendingLinks.append(uri)
    }
  }

  func handle(urls: [URL]) {
    for url in urls {
      deliver(uri: url.absoluteString)
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  // MARK: - 菜单

  func installMenu() {
    let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "DSH Go Mac"
    let main = NSMenu()

    // 应用
    let appItem = NSMenuItem()
    main.addItem(appItem)
    let appMenu = NSMenu()
    appItem.submenu = appMenu
    appMenu.addItem(withTitle: "关于 \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    let phone = NSMenuItem(title: "竖屏版式", action: #selector(togglePhoneMode(_:)), keyEquivalent: "m")
    phone.keyEquivalentModifierMask = [.command, .shift]
    phone.target = self
    phone.state = mode == .phone ? .on : .off
    phoneMenuItem = phone
    appMenu.addItem(phone)
    appMenu.addItem(.separator())
    let services = NSMenuItem(title: "服务", action: nil, keyEquivalent: "")
    let servicesMenu = NSMenu()
    services.submenu = servicesMenu
    appMenu.addItem(services)
    NSApp.servicesMenu = servicesMenu
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "隐藏 \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    let hideOthers = NSMenuItem(title: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    hideOthers.keyEquivalentModifierMask = [.command, .option]
    appMenu.addItem(hideOthers)
    appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "退出 \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

    // 显示
    let viewItem = NSMenuItem()
    main.addItem(viewItem)
    let view = NSMenu(title: "显示")
    viewItem.submenu = view
    let fullScreen = NSMenuItem(title: "进入全屏", action: #selector(toggleFullScreenAction(_:)), keyEquivalent: "f")
    fullScreen.keyEquivalentModifierMask = [.command, .control]
    fullScreen.target = self
    view.addItem(fullScreen)

    // 窗口
    let windowItem = NSMenuItem()
    main.addItem(windowItem)
    let windowMenu = NSMenu(title: "窗口")
    windowItem.submenu = windowMenu
    windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    NSApp.windowsMenu = windowMenu

    // 帮助
    let helpItem = NSMenuItem()
    main.addItem(helpItem)
    let help = NSMenu(title: "帮助")
    helpItem.submenu = help
    let guide = NSMenuItem(title: "DSH Go 使用指南", action: #selector(openGuide(_:)), keyEquivalent: "?")
    guide.keyEquivalentModifierMask = [.command]
    guide.target = self
    help.addItem(guide)
    NSApp.helpMenu = help

    NSApp.mainMenu = main
  }

  @objc private func togglePhoneMode(_ sender: NSMenuItem) {
    applyMode(mode == .phone ? .adaptive : .phone, persist: true)
  }

  @objc private func toggleFullScreenAction(_ sender: NSMenuItem) {
    window?.toggleFullScreen(nil)
  }

  @objc private func openGuide(_ sender: NSMenuItem) {
    if let url = URL(string: "https://forum.dshtui.com") {
      NSWorkspace.shared.open(url)
    }
  }
}

/// `dsh/window/events`
private final class WindowStreamHandler: NSObject, FlutterStreamHandler {
  weak var host: MacHost?
  init(host: MacHost) { self.host = host }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    host?.setSink(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    host?.setSink(nil)
    return nil
  }
}

/// Mac 上不适用、但 Dart 会调到的通道：给一个明确的答复，而不是 MissingPluginException。
enum MacStubs {
  static func attach(messenger: FlutterBinaryMessenger) {
    register("dsh/launch", messenger) { call, result in
      switch call.method {
      case "begin", "snapshot":
        result(nil) // 没有 Android 12 的系统启动画面
      case "reveal":
        result(false)
      default:
        result(nil)
      }
    }
    register("dsh/launch_clip", messenger) { _, result in result(nil) }
    register("dsh/share", messenger) { call, result in
      switch call.method {
      case "ready": result(true)
      default: result(nil)
      }
    }
    register("dsh/shortcuts", messenger) { call, result in
      // 桌面图标快捷方式在 Mac 上不存在；记住最近对话只对 Android 桌面有用。
      switch call.method {
      case "ready": result(true)
      default: result(nil)
      }
    }
    register("dsh/launcher_icon", messenger) { _, result in result(nil) }
    register("dsh/picture_shortcut", messenger) { _, result in result(nil) }
    register("dsh/dynamic_color", messenger) { _, result in result(nil) }
    register("dsh/performance", messenger) { _, result in result(nil) }
    register("dsh/islands", messenger) { call, result in
      switch call.method {
      case "device": result(["sdk": 0, "manufacturer": "Apple", "model": "Mac"])
      case "appPss": result(0)
      default: result(nil)
      }
    }
    register("dsh/native-media", messenger) { call, result in
      switch call.method {
      case "capabilities":
        result(["audio": false, "video": false, "overlay": false, "speech": false])
      default:
        result(nil)
      }
    }
    register("dsh/native-files", messenger) { call, result in
      switch call.method {
      case "capabilities":
        result(["files": false])
      default:
        result(nil)
      }
    }
    register("dsh/diagnostics", messenger) { call, result in
      switch call.method {
      case "info":
        result([
          "app": ["version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"],
          "device": ["model": "Mac", "os": "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"],
          "manifest": [:],
          "voice": [:],
        ])
      default:
        result(nil)
      }
    }
    register("dsh/usage", messenger) { call, result in
      switch call.method {
      case "device":
        result([String: Any]())
      default:
        result(nil)
      }
    }
    register("dsh/update", messenger) { call, result in
      switch call.method {
      case "info":
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1") ?? 1
        result([
          "versionName": version,
          "versionCode": build,
          "abi": "arm64",
          "canRequestInstalls": false,
        ])
      case "canRequestInstalls":
        result(false)
      case "openInstallPermission":
        result(false)
      case "openWithSystem":
        if let args = call.arguments as? [String: Any], let path = args["path"] as? String {
          NSWorkspace.shared.open(URL(fileURLWithPath: path))
          result(true)
        } else {
          result(false)
        }
      default:
        result(nil)
      }
    }
  }

  private static func register(
    _ name: String,
    _ messenger: FlutterBinaryMessenger,
    _ handler: @escaping (FlutterMethodCall, @escaping FlutterResult) -> Void
  ) {
    let channel = FlutterMethodChannel(name: name, binaryMessenger: messenger)
    channel.setMethodCallHandler(handler)
  }
}


// MARK: - 菜单栏 Live Activity


/// 状态栏胶囊：引擎/回合/待批准的直接映射，点开是 popover。
/// Dart 通过 `dsh/menubar` 推 `state`，这里通过 `action` 回动作。
final class MacMenuBar: NSObject {
  static let shared = MacMenuBar()

  private var statusItem: NSStatusItem?
  private var popover: NSPopover?
  private var panel: MacMenuBarPanel?
  private var channel: FlutterMethodChannel?
  private var state: [String: Any] = [:]

  func attach(messenger: FlutterBinaryMessenger) {
    guard statusItem == nil else { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = item.button {
      button.image = NSImage(systemSymbolName: "water.waves", accessibilityDescription: "DSH Go")
      button.imagePosition = .imageLeading
      button.target = self
      button.action = #selector(togglePopover)
      button.sendAction(on: [.leftMouseUp])
    }
    statusItem = item

    let panel = MacMenuBarPanel()
    panel.onAction = { [weak self] name in self?.perform(name) }
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = panel
    self.panel = panel
    self.popover = popover

    let channel = FlutterMethodChannel(name: "dsh/menubar", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "state", let args = call.arguments as? [String: Any] else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.apply(args)
      result(nil)
    }
    self.channel = channel
  }

  private func apply(_ args: [String: Any]) {
    state = args
    guard let button = statusItem?.button else { return }
    let running = args["running"] as? Bool ?? false
    let pending = args["pending"] as? Int ?? 0
    let done = args["done"] as? Bool ?? false
    let elapsed = args["elapsed"] as? Int ?? 0
    let host = args["host"] as? String ?? ""

    let symbol: String
    var tint: NSColor?
    if running {
      symbol = "waveform"
      tint = .controlAccentColor
    } else if pending > 0 {
      symbol = "exclamationmark.circle.fill"
      tint = .systemOrange
    } else if done {
      symbol = "checkmark.circle.fill"
      tint = .systemGreen
    } else {
      symbol = "water.waves"
    }
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "DSH Go")
    button.contentTintColor = tint
    button.title = running ? " \(elapsed)s" : (pending > 0 ? " \(pending)" : "")
    statusItem?.length = button.title.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
    button.toolTip = running ? "\(host) · 回合进行中 \(elapsed)s" : (pending > 0 ? "\(host) · \(pending) 个待批准" : host)

    updatePulse(pending > 0)
    panel?.apply(args)
  }

  private func updatePulse(_ on: Bool) {
    guard let button = statusItem?.button else { return }
    button.wantsLayer = true
    guard let layer = button.layer else { return }
    if on && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      if layer.animation(forKey: "pulse") != nil { return }
      let animation = CABasicAnimation(keyPath: "opacity")
      animation.fromValue = 1.0
      animation.toValue = 0.45
      animation.duration = 0.9
      animation.autoreverses = true
      animation.repeatCount = .infinity
      layer.add(animation, forKey: "pulse")
    } else {
      layer.removeAnimation(forKey: "pulse")
      layer.opacity = 1
    }
  }

  @objc private func togglePopover() {
    guard let popover, let button = statusItem?.button else { return }
    if popover.isShown {
      popover.performClose(nil)
      return
    }
    panel?.apply(state)
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    NSApp.activate(ignoringOtherApps: true)
  }

  private func perform(_ name: String) {
    popover?.performClose(nil)
    showWindow()
    if name != "openWindow" {
      channel?.invokeMethod("action", arguments: name)
    }
  }

  private func showWindow() {
    NSApp.activate(ignoringOtherApps: true)
    let window = NSApp.windows.first { $0 is MainFlutterWindow }
      ?? NSApp.windows.first { $0.contentViewController is FlutterViewController }
    window?.makeKeyAndOrderFront(nil)
  }
}

private final class MacMenuBarPanel: NSViewController {
  var onAction: ((String) -> Void)?

  private let stack = NSStackView()

  override func loadView() {
    let root = NSView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 9
    stack.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
      root.widthAnchor.constraint(equalToConstant: 272),
    ])
    view = root
  }

  func apply(_ state: [String: Any]) {
    let running = state["running"] as? Bool ?? false
    let pending = state["pending"] as? Int ?? 0
    let elapsed = state["elapsed"] as? Int ?? 0
    let host = state["host"] as? String ?? "DSH Go Mac"
    let kind = state["pendingKind"] as? String

    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

    stack.addArrangedSubview(label("DSH Go Mac", size: 13, weight: .semibold))
    stack.addArrangedSubview(label(host, size: 11, color: .secondaryLabelColor))

    let status = running
      ? "回合进行中 · \(elapsed)s"
      : pending > 0
      ? "\(pending) 个待批准"
      : "空闲"
    stack.addArrangedSubview(label(status, size: 12, color: running ? .controlAccentColor : (pending > 0 ? .systemOrange : .secondaryLabelColor)))

    if pending > 0 {
      let kindText = kind == "approval" ? "批准" : (kind == "plan" ? "计划" : (kind == "question" ? "提问" : "确认"))
      stack.addArrangedSubview(button("去处理\(kindText)", action: "openPending", prominent: true))
    }

    let row = NSStackView()
    row.orientation = .horizontal
    row.spacing = 8
    if running {
      row.addArrangedSubview(button("停止", action: "stop", prominent: false))
    }
    row.addArrangedSubview(button("新建对话", action: "newChat", prominent: false))
    row.addArrangedSubview(button("打开窗口", action: "openWindow", prominent: false))
    stack.addArrangedSubview(row)

    preferredContentSize = NSSize(width: 272, height: stack.fittingSize.height + 24)
    view.layoutSubtreeIfNeeded()
  }

  private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = NSFont.systemFont(ofSize: size, weight: weight)
    field.textColor = color
    return field
  }

  private func button(_ title: String, action: String, prominent: Bool) -> NSButton {
    let button = NSButton(title: title, target: self, action: #selector(tapped(_:)))
    button.identifier = NSUserInterfaceItemIdentifier(action)
    button.bezelStyle = .rounded
    button.controlSize = .small
    if prominent {
      button.contentTintColor = .systemOrange
    }
    return button
  }

  @objc private func tapped(_ sender: NSButton) {
    guard let name = sender.identifier?.rawValue else { return }
    onAction?(name)
  }
}

// MARK: - Mac control (Peekaboo)

/// The Mac control settings page talks to Peekaboo, a Swift automation CLI.
/// This bridge only owns configuration, helper extraction and permission
/// reporting; the model-facing tools come from `peekaboo mcp serve`.
///
/// Two pinned builds ship inside the app so Mac control also works on macOS 14:
/// Peekaboo 4.9.8 on macOS 15+ (full tool set, daemon, remote bridge) and the
/// 3.0.0-beta1 compatibility build on macOS 14 — the last release whose CLI
/// manifest declares `.macOS(.v14)`, so its binary loads on Sonoma.
final class MacPeekaboo {
  static let shared = MacPeekaboo()

  /// Which bundled Peekaboo build this Mac can run.
  private enum HelperFlavor: String {
    case modern
    case legacy

    static func forMajorVersion(_ major: Int) -> HelperFlavor {
      major >= 15 ? .modern : .legacy
    }

    var resourceDirectory: String { self == .legacy ? "peekaboo-legacy" : "peekaboo" }

    var files: [String] {
      self == .legacy
        ? ["peekaboo", "VERSION", "LICENSE"]
        : ["peekaboo", "libswiftCompatibilitySpan.dylib", "VERSION", "LICENSE"]
    }

    /// 4.9.8 links the back-deployed Span compatibility dylib; 3.0.0-beta1 was
    /// built for macOS 14 and carries no extra library.
    var requiresSpanCompatibilityLibrary: Bool { self == .modern }

    /// `peekaboo daemon` only exists in 4.9.8.
    var supportsDaemon: Bool { self == .modern }

    /// 4.9.8 exposes a separate "Event Synthesizing" TCC service; on macOS 14
    /// synthetic events are covered by Accessibility.
    var hasEventSynthesizingService: Bool { self == .modern }
  }

  private let fm = FileManager.default
  private var channel: FlutterMethodChannel?

  private var support: URL {
    let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    return base.appendingPathComponent(
      Bundle.main.bundleIdentifier ?? "io.github.billwgong.dshgomac",
      isDirectory: true
    )
  }

  private var helperDir: URL { support.appendingPathComponent("peekaboo", isDirectory: true) }
  private var helper: URL { helperDir.appendingPathComponent("peekaboo") }
  private var configFile: URL { support.appendingPathComponent("mac-peekaboo.json") }

  private var osVersion: String {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
  }

  private var systemMajorVersion: Int {
    ProcessInfo.processInfo.operatingSystemVersion.majorVersion
  }

  private var flavor: HelperFlavor { HelperFlavor.forMajorVersion(systemMajorVersion) }

  /// Mac control needs macOS 14: 4.9.8 covers 15+, the compatibility build covers 14.
  private var supported: Bool {
    systemMajorVersion >= 14
  }

  private var enabled: Bool {
    guard supported,
          let data = try? Data(contentsOf: configFile),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return false }
    return object["enabled"] as? Bool ?? false
  }

  func attach(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "dsh/mac_peekaboo", binaryMessenger: messenger)
    channel?.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "status":
        DispatchQueue.global(qos: .userInitiated).async {
          let payload = self.payload()
          DispatchQueue.main.async { result(payload) }
        }
      case "setEnabled":
        let value = (call.arguments as? [String: Any])?["enabled"] as? Bool ?? false
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            try self.writeEnabled(value)
            if !value { self.stopDaemon() }
            let payload = self.payload()
            DispatchQueue.main.async { result(payload) }
          } catch {
            DispatchQueue.main.async { result(FlutterError(code: "helper", message: error.localizedDescription, details: nil)) }
          }
        }
      case "requestPermission":
        let kind = (call.arguments as? [String: Any])?["kind"] as? String ?? ""
        DispatchQueue.global(qos: .userInitiated).async {
          let ok = self.requestPermission(kind)
          DispatchQueue.main.async { result(ok) }
        }
      case "openSettings":
        let kind = (call.arguments as? [String: Any])?["kind"] as? String ?? ""
        self.openSettings(kind)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func payload() -> [String: Any] {
    let osSupported = supported
    let flavor = self.flavor
    if !osSupported {
      return [
        "supported": false,
        "osVersion": osVersion,
        "helperFlavor": NSNull(),
        "eventSynthesizingSupported": false,
        "enabled": false,
        "helperReady": false,
        "helperVersion": NSNull(),
        "permissions": ["screenRecording": false, "accessibility": false, "eventSynthesizing": false],
      ]
    }

    var helperError: String?
    do {
      try ensureHelper()
    } catch {
      helperError = error.localizedDescription
    }
    let permissions = helperFilesPresent ? self.permissionStatus() : [:]
    return [
      "supported": true,
      "osVersion": osVersion,
      "helperFlavor": flavor.rawValue,
      "eventSynthesizingSupported": flavor.hasEventSynthesizingService,
      "enabled": enabled,
      "helperReady": helperFilesPresent,
      "helperVersion": helperVersion ?? NSNull(),
      "permissions": [
        "screenRecording": permissions["screenRecording"] ?? false,
        "accessibility": permissions["accessibility"] ?? false,
        "eventSynthesizing": permissions["eventSynthesizing"] ?? false,
      ],
      "error": helperError ?? NSNull(),
    ]
  }

  private var helperFilesPresent: Bool {
    guard fm.isExecutableFile(atPath: helper.path) else { return false }
    // Only 4.9.8 needs the back-deployed Span compatibility library.
    return !flavor.requiresSpanCompatibilityLibrary
      || fm.fileExists(atPath: helperDir.appendingPathComponent("libswiftCompatibilitySpan.dylib").path)
  }

  private var helperVersion: String? {
    guard let data = try? String(contentsOf: helperDir.appendingPathComponent("VERSION"), encoding: .utf8) else {
      return nil
    }
    return data.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func ensureHelper() throws {
    guard supported else { throw NSError(domain: "dsh.mac.peekaboo", code: 1, userInfo: [NSLocalizedDescriptionKey: "需要 macOS 14 或更高版本"]) }
    let flavor = self.flavor
    try fm.createDirectory(at: helperDir, withIntermediateDirectories: true)
    guard let source = assetURL(for: flavor) else {
      throw NSError(domain: "dsh.mac.peekaboo", code: 2, userInfo: [NSLocalizedDescriptionKey: "安装包缺少 Peekaboo（\(flavor.resourceDirectory)）"])
    }
    for name in flavor.files {
      let from = source.appendingPathComponent(name)
      let to = helperDir.appendingPathComponent(name)
      guard fm.fileExists(atPath: from.path) else { continue }
      if fm.fileExists(atPath: to.path) {
        // Copy only when the bundled file changed (an app update or an OS upgrade
        // that switches helper flavor).
        if let a = try? Data(contentsOf: from), let b = try? Data(contentsOf: to), a == b { continue }
        try? fm.removeItem(at: to)
      }
      try fm.copyItem(at: from, to: to)
    }
    var binaries = [helper]
    if flavor.requiresSpanCompatibilityLibrary {
      binaries.append(helperDir.appendingPathComponent("libswiftCompatibilitySpan.dylib"))
    }
    for binary in binaries {
      try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
    }
    // The app may itself be quarantined; do not let that block the extracted helper.
    for binary in binaries {
      let xattr = Process()
      xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
      xattr.arguments = ["-d", "com.apple.quarantine", binary.path]
      try? xattr.run()
      xattr.waitUntilExit()
    }
  }

  private func assetURL(for flavor: HelperFlavor) -> URL? {
    let bases = [
      Bundle.main.resourceURL?.appendingPathComponent(flavor.resourceDirectory, isDirectory: true),
      Bundle.main.privateFrameworksURL?.appendingPathComponent(
        "App.framework/Resources/flutter_assets/assets/\(flavor.resourceDirectory)"
      ),
    ]
    return bases.compactMap { $0 }.first { fm.fileExists(atPath: $0.appendingPathComponent("peekaboo").path) }
  }

  private func environment() -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    env["PEEKABOO_CONFIG_DIR"] = helperDir.appendingPathComponent("config").path
    if flavor.supportsDaemon {
      env["PEEKABOO_DAEMON_SOCKET"] = helperDir.appendingPathComponent("daemon.sock").path
    }
    env["PEEKABOO_AI_PROVIDERS"] = ""
    env["PEEKABOO_LOG_LEVEL"] = "error"
    return env
  }

  private func runHelper(_ args: [String], timeout: TimeInterval = 12) -> String? {
    guard helperFilesPresent else { return nil }
    let process = Process()
    process.executableURL = helper
    process.arguments = args
    process.environment = environment()
    let out = Pipe()
    process.standardOutput = out
    process.standardError = Pipe()
    do { try process.run() } catch { return nil }
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning && Date() < deadline { usleep(50_000) }
    if process.isRunning { process.terminate() }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    return String(data: data, encoding: .utf8)
  }

  private func permissionStatus() -> [String: Bool] {
    // 4.9.8 knows remote permission hosts (`--no-remote`); 3.0.0-beta1 predates
    // them, so asking with that flag would fail before printing any JSON.
    let raw = flavor.hasEventSynthesizingService
      ? runHelper(["permissions", "status", "--json", "--no-remote"])
      : runHelper(["permissions", "status", "--json"])
    guard let raw,
          let data = raw.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let body = object["data"]
    else { return [:] }
    // 4.9.8: {"data": {"permissions": [...]}}; 3.0.0-beta1: {"data": [...]}.
    let rows: [[String: Any]]
    if let list = body as? [[String: Any]] {
      rows = list
    } else if let dict = body as? [String: Any], let list = dict["permissions"] as? [[String: Any]] {
      rows = list
    } else {
      return [:]
    }
    var out: [String: Bool] = [:]
    for row in rows {
      guard let name = row["name"] as? String else { continue }
      let granted = row["isGranted"] as? Bool ?? false
      switch name.lowercased() {
      case "screen recording": out["screenRecording"] = granted
      case "accessibility": out["accessibility"] = granted
      case "event synthesizing": out["eventSynthesizing"] = granted
      default: break
      }
    }
    return out
  }

  private func writeEnabled(_ value: Bool) throws {
    try fm.createDirectory(at: support, withIntermediateDirectories: true)
    if value { try ensureHelper() }
    let data = try JSONSerialization.data(withJSONObject: ["enabled": value], options: [.prettyPrinted, .sortedKeys])
    let temp = configFile.appendingPathExtension("tmp")
    try data.write(to: temp, options: .atomic)
    if fm.fileExists(atPath: configFile.path) { try? fm.removeItem(at: configFile) }
    try fm.moveItem(at: temp, to: configFile)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configFile.path)
  }

  private func requestPermission(_ kind: String) -> Bool {
    guard supported else { return false }
    do { try ensureHelper() } catch { return false }
    let flavor = self.flavor
    let mapped: String
    let url: String
    switch kind {
    case "accessibility":
      mapped = "accessibility"
      url = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    case "eventSynthesizing" where flavor.hasEventSynthesizingService:
      mapped = "event-synthesizing"
      url = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    case "eventSynthesizing":
      // macOS 14 has no separate Event Synthesizing service: synthetic CGEvents
      // are covered by Accessibility there, which is also what the page links to.
      _ = requestAccessibilityPrompt()
      openPrivacyPane(accessibility: true)
      return true
    default:
      mapped = "screen-recording"
      url = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    }
    if flavor.hasEventSynthesizingService {
      _ = runHelper(["permissions", "request", mapped, "--no-remote"], timeout: 20)
    } else {
      // 3.0.0-beta1 has no `permissions request` subcommand, so ask TCC from the
      // app itself. The helper runs as our child, so macOS records the grant under
      // DSH Go Mac (dsh_go) just like the helper-driven prompt would.
      switch mapped {
      case "accessibility": _ = requestAccessibilityPrompt()
      default: requestScreenRecordingPrompt()
      }
    }
    if let link = URL(string: url) { NSWorkspace.shared.open(link) }
    return true
  }

  /// Asks TCC to show the Accessibility prompt for the responsible app.
  @discardableResult
  private func requestAccessibilityPrompt() -> Bool {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
  }

  /// Asks TCC to show the Screen Recording prompt without capturing anything.
  private func requestScreenRecordingPrompt() {
    _ = CGRequestScreenCaptureAccess()
  }

  private func openPrivacyPane(accessibility: Bool) {
    let url = accessibility
      ? "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
      : "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    if let link = URL(string: url) { NSWorkspace.shared.open(link) }
  }

  private func openSettings(_ kind: String) {
    openPrivacyPane(accessibility: kind == "accessibility" || kind == "eventSynthesizing")
  }

  private func stopDaemon() {
    // 3.0.0-beta1 has no daemon; the MCP server dies with the engine anyway.
    guard flavor.supportsDaemon else { return }
    _ = runHelper(["daemon", "stop"], timeout: 8)
  }
}
