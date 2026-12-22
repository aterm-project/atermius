import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var sshChannel: FlutterMethodChannel?
  private var transferChannel: FlutterMethodChannel?
  private var mcpChannel: FlutterMethodChannel?
  private var externalEditChannel: FlutterMethodChannel?
  private var rdpStorageChannel: FlutterMethodChannel?
  private var keyboardCaptureChannel: FlutterMethodChannel?
  private var fileDragOut: FileDragOutChannel?
  private var icloudSyncChannel: ICloudSyncChannel?

  private var keyboardCaptureArmed = false
  /// Set between UIScene.willDeactivate and didActivate (activationState still reads
  /// foregroundActive while the scene is deactivating).
  private var keyboardCaptureSceneDeactivating = false
  private var keyboardCaptureLastFocus: Bool?
  private var keyboardCaptureObservers: [NSObjectProtocol] = []
  /// Built once: UIKit may stop delivering key commands whose array changes identity per query.
  private lazy var keyboardCaptureCommands: [UIKeyCommand] = self.makeKeyboardCaptureCommands()

  private var sshRevision: Int = 0
  private var sshSessions: Int = 0
  private var sshBackgroundTask: UIBackgroundTaskIdentifier = .invalid

  private var transferTasks: [String: UIBackgroundTaskIdentifier] = [:]
  private var transferTimers: [String: Timer] = [:]

  private var mcpLeaseId: String?

  private var pcmAudio: PcmAudio?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    installKeyboardCaptureObservers()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    FlutterMethodChannel(name: "atermius/device_info", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        if call.method == "name" {
          result(UIDevice.current.name)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    setupSshKeepaliveChannel(messenger: messenger)
    setupTransferForegroundChannel(messenger: messenger)
    setupMcpForegroundChannel(messenger: messenger)
    setupMcpNativeBridgeChannel(messenger: messenger)
    setupExternalEditChannel(messenger: messenger)
    setupRdpStorageChannel(messenger: messenger)
    setupKeyboardCaptureChannel(messenger: messenger)
    setupBackupExclusionChannel(messenger: messenger)
    fileDragOut = FileDragOutChannel(messenger: messenger)
    pcmAudio = PcmAudio(messenger: messenger)
    icloudSyncChannel = ICloudSyncChannel(messenger: messenger)
  }

  // MARK: - Backup exclusion (`atermius/backup_exclusion`)

  /// Device-local files (remote access keys and audit, Background Service
  /// settings) must not travel to another device through an iCloud or
  /// computer backup: `exclude` marks the absolute path given (a file or
  /// directory inside this app's container) with
  /// `NSURLIsExcludedFromBackupKey`. A path outside the container is refused.
  private func setupBackupExclusionChannel(messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "atermius/backup_exclusion", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "exclude" else {
          result(FlutterMethodNotImplemented)
          return
        }
        let path = (call.arguments as? String)
          ?? ((call.arguments as? [String: Any])?["path"] as? String)
        guard let raw = path, raw.hasPrefix("/"), raw.count <= 4096 else {
          result(FlutterError(code: "invalid_arguments", message: "Expected an absolute path", details: nil))
          return
        }
        let target = URL(fileURLWithPath: raw).standardizedFileURL.resolvingSymlinksInPath()
        let container = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL
          .resolvingSymlinksInPath().path
        guard target.path.hasPrefix(container + "/") else {
          result(false)
          return
        }
        var url = target
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
          try url.setResourceValues(values)
          result(true)
        } catch {
          result(false)
        }
      }
  }

  // MARK: - Scene Lifecycle Background Task Rotation

  private func hasForegroundScene(excluding scene: UIScene? = nil) -> Bool {
    return UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .contains {
        $0 !== scene &&
          ($0.activationState == .foregroundActive || $0.activationState == .foregroundInactive)
      }
  }

  func handleSceneDidEnterBackground(_ scene: UIScene) {
    guard !hasForegroundScene(excluding: scene) else { return }
    handleDidEnterBackground()
  }

  func handleSceneWillEnterForeground(_ scene: UIScene) {
    handleWillEnterForeground()
  }

  private func handleDidEnterBackground() {
    revokeMcpLease(reason: "background_unprotected")
    if sshSessions > 0 {
      acquireSshBackgroundTaskIfNeeded()
      sshRevision += 1
      sshChannel?.invokeMethod("state", arguments: [
        "revision": sshRevision,
        "active": sshBackgroundTask != .invalid,
        "starting": false,
        "notifications": false,
      ])
    }
  }

  private func handleWillEnterForeground() {
    endSshBackgroundTask()
    if sshSessions > 0 {
      sshRevision += 1
      sshChannel?.invokeMethod("state", arguments: [
        "revision": sshRevision,
        "active": true,
        "starting": false,
        "notifications": false,
      ])
    }
  }

  // MARK: - SSH Background Keepalive (`atermius/ssh_keepalive`)

  private func acquireSshBackgroundTaskIfNeeded() {
    guard sshBackgroundTask == .invalid else { return }
    var taskId: UIBackgroundTaskIdentifier = .invalid
    taskId = UIApplication.shared.beginBackgroundTask(withName: "com.atermius.ssh_keepalive") { [weak self] in
      guard let self = self else {
        if taskId != .invalid {
          UIApplication.shared.endBackgroundTask(taskId)
        }
        return
      }
      let expiredId = self.sshBackgroundTask != .invalid ? self.sshBackgroundTask : taskId
      self.sshBackgroundTask = .invalid
      self.sshRevision += 1
      self.sshChannel?.invokeMethod("state", arguments: [
        "revision": self.sshRevision,
        "active": false,
        "starting": false,
        "notifications": false,
        "reason": "timeout",
      ])
      if expiredId != .invalid {
        UIApplication.shared.endBackgroundTask(expiredId)
      }
    }
    sshBackgroundTask = taskId
  }

  private func endSshBackgroundTask() {
    guard sshBackgroundTask != .invalid else { return }
    let taskId = sshBackgroundTask
    sshBackgroundTask = .invalid
    UIApplication.shared.endBackgroundTask(taskId)
  }

  private func setupSshKeepaliveChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "atermius/ssh_keepalive",
      binaryMessenger: messenger
    )
    sshChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      guard call.method == "sync" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let args = call.arguments as? [String: Any]
      let sessions = max(0, (args?["sessions"] as? Int) ?? 0)
      self.sshSessions = sessions
      self.sshRevision += 1
      if sessions > 0 {
        if !self.hasForegroundScene() {
          self.acquireSshBackgroundTaskIfNeeded()
        }
        let isActive = self.hasForegroundScene() || self.sshBackgroundTask != .invalid
        var reply: [String: Any] = [
          "revision": self.sshRevision,
          "active": isActive,
          "starting": false,
          "notifications": false,
        ]
        if !isActive {
          reply["reason"] = "timeout"
        }
        result(reply)
      } else {
        self.endSshBackgroundTask()
        result([
          "revision": self.sshRevision,
          "active": false,
          "starting": false,
          "notifications": false,
        ])
      }
    }
  }

  // MARK: - File Transfer Foreground Guard (`atermius/transfer_foreground`)

  private func releaseTransferLease(_ leaseId: String) {
    transferTimers.removeValue(forKey: leaseId)?.invalidate()
    if let taskId = transferTasks.removeValue(forKey: leaseId), taskId != .invalid {
      UIApplication.shared.endBackgroundTask(taskId)
    }
  }

  private func scheduleTransferLeaseTimeout(_ leaseId: String) {
    transferTimers[leaseId]?.invalidate()
    transferTimers[leaseId] = Timer.scheduledTimer(withTimeInterval: 90.0, repeats: false) { [weak self] _ in
      self?.releaseTransferLease(leaseId)
    }
  }

  private func setupTransferForegroundChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "atermius/transfer_foreground",
      binaryMessenger: messenger
    )
    transferChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      let args = call.arguments as? [String: Any]
      guard let leaseId = args?["leaseId"] as? String, !leaseId.isEmpty, leaseId.count <= 128 else {
        result(call.method == "release" ? nil : false)
        return
      }
      switch call.method {
      case "acquire":
        self.releaseTransferLease(leaseId)
        var taskId: UIBackgroundTaskIdentifier = .invalid
        taskId = UIApplication.shared.beginBackgroundTask(withName: "com.atermius.transfer.\(leaseId)") { [weak self] in
          guard let self = self, self.transferTasks[leaseId] == taskId else { return }
          self.releaseTransferLease(leaseId)
        }
        guard taskId != .invalid else {
          result(false)
          return
        }
        self.transferTasks[leaseId] = taskId
        self.scheduleTransferLeaseTimeout(leaseId)
        result(true)
      case "renew":
        guard self.transferTasks[leaseId] != nil else {
          result(false)
          return
        }
        self.scheduleTransferLeaseTimeout(leaseId)
        result(true)
      case "release":
        self.releaseTransferLease(leaseId)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // MARK: - MCP Foreground Guard (`atermius/mcp_foreground`)

  private func revokeMcpLease(reason: String) {
    guard let leaseId = mcpLeaseId else { return }
    mcpLeaseId = nil
    mcpChannel?.invokeMethod("revoked", arguments: ["leaseId": leaseId, "reason": reason])
  }

  private func setupMcpForegroundChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "atermius/mcp_foreground",
      binaryMessenger: messenger
    )
    mcpChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any]
      guard let leaseId = args?["leaseId"] as? String, !leaseId.isEmpty, leaseId.count <= 128 else {
        result(FlutterError(code: "invalid_lease", message: "Missing leaseId", details: nil))
        return
      }
      switch call.method {
      case "start":
        guard self.hasForegroundScene() else {
          result(["active": false, "notifications": false])
          return
        }
        if self.mcpLeaseId != leaseId {
          self.revokeMcpLease(reason: "replaced")
        }
        self.mcpLeaseId = leaseId
        result(["active": true, "notifications": false])
      case "stop":
        if self.mcpLeaseId == leaseId {
          self.mcpLeaseId = nil
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // MARK: - External File Open / Share Sheet (`atermius/external_edit`)

  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .sorted { lhs, rhs in
        let lhsActive = lhs.activationState == .foregroundActive ? 0 : 1
        let rhsActive = rhs.activationState == .foregroundActive ? 0 : 1
        return lhsActive < rhsActive
      }
    guard let root = scenes.first?.windows.first(where: { $0.isKeyWindow })?.rootViewController
      ?? scenes.first?.windows.first?.rootViewController else {
      return nil
    }
    var current = root
    while let presented = current.presentedViewController, !presented.isBeingDismissed {
      current = presented
    }
    return current
  }

  private func setupExternalEditChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "atermius/external_edit",
      binaryMessenger: messenger
    )
    externalEditChannel = channel
    channel.setMethodCallHandler { call, result in
      guard call.method == "open" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String,
            path.hasPrefix("/"),
            FileManager.default.fileExists(atPath: path) else {
        result(FlutterError(code: "file_not_found", message: "Local copy does not exist", details: nil))
        return
      }
      guard let presenter = Self.topViewController() else {
        result(FlutterError(code: "no_presenter", message: "No active window scene", details: nil))
        return
      }
      let fileUrl = URL(fileURLWithPath: path)
      let activityController = UIActivityViewController(
        activityItems: [fileUrl],
        applicationActivities: nil
      )
      if let popover = activityController.popoverPresentationController {
        popover.sourceView = presenter.view
        popover.sourceRect = CGRect(
          x: presenter.view.bounds.midX,
          y: presenter.view.bounds.midY,
          width: 1,
          height: 1
        )
        popover.permittedArrowDirections = []
      }
      presenter.present(activityController, animated: true) {
        result(nil)
      }
    }
  }

  // MARK: - RDP Local Folder Redirection (`atermius/rdp_storage`)

  private func setupRdpStorageChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "atermius/rdp_storage",
      binaryMessenger: messenger
    )
    rdpStorageChannel = channel
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "roots":
        guard let docUrl = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
          result([])
          return
        }
        try? FileManager.default.createDirectory(at: docUrl, withIntermediateDirectories: true)
        result([
          [
            "path": docUrl.path,
            "label": "Files (Atermius)",
            "primary": true,
          ],
        ])
      case "checkAccess", "requestAccess":
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // MARK: - Keyboard Capture (`atermius/keyboard_capture`)

  // Flutter already receives hardware-keyboard presses through pressesBegan.
  // Since iOS 15 the text input and focus systems (notably Full Keyboard Access
  // navigation) see navigation keys first and may consume them before Flutter.
  // While Dart arms capture and the scene is foreground-active with its window
  // key, the app delegate (the end of the responder chain) offers key commands
  // with wantsPriorityOverSystemBehavior for those keys; each fired command is
  // forwarded to Dart as a key down+up pair for the remote computer.
  // iPadOS-level shortcuts (Command+Tab, Command+Space, Command+H, the Globe
  // key, screenshots) are handled outside the app and cannot be captured.
  // Key contents only travel in memory to Dart; nothing is logged or stored.

  private func keyboardCaptureState(includeFocus: Bool) -> [String: Any] {
    var state: [String: Any] = [
      "supported": true,
      "permission": "notRequired",
    ]
    if includeFocus {
      state["windowFocused"] = keyboardCaptureWindowFocused()
    }
    return state
  }

  private func keyboardCaptureWindow() -> UIWindow? {
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      if let window = scene.windows.first(where: { $0.rootViewController is FlutterViewController }) {
        return window
      }
    }
    return nil
  }

  /// Focus rule: the Flutter scene is foreground-active and its window is key.
  private func keyboardCaptureWindowFocused() -> Bool {
    guard !keyboardCaptureSceneDeactivating,
          let window = keyboardCaptureWindow(),
          let scene = window.windowScene else {
      return false
    }
    return scene.activationState == .foregroundActive && window.isKeyWindow
  }

  private func setupKeyboardCaptureChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "atermius/keyboard_capture",
      binaryMessenger: messenger
    )
    keyboardCaptureChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(["supported": false, "permission": "notRequired"])
        return
      }
      switch call.method {
      case "configure":
        let args = call.arguments as? [String: Any]
        self.keyboardCaptureArmed = (args?["armed"] as? Bool) ?? false
        result(self.keyboardCaptureState(includeFocus: false))
      case "getState":
        result(self.keyboardCaptureState(includeFocus: true))
      case "requestPermission":
        result(self.keyboardCaptureState(includeFocus: false))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func installKeyboardCaptureObservers() {
    let center = NotificationCenter.default
    let sceneEvents: [(Notification.Name, Bool)] = [
      (UIScene.didActivateNotification, false),
      (UIScene.willDeactivateNotification, true),
    ]
    for (name, deactivating) in sceneEvents {
      keyboardCaptureObservers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
          self?.keyboardCaptureSceneChanged(note, deactivating: deactivating)
        }
      )
    }
    for name in [UIWindow.didBecomeKeyNotification, UIWindow.didResignKeyNotification] {
      keyboardCaptureObservers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          self?.emitKeyboardCaptureFocus()
        }
      )
    }
  }

  private func keyboardCaptureSceneChanged(_ note: Notification, deactivating: Bool) {
    if let scene = note.object as? UIScene,
       let ownScene = keyboardCaptureWindow()?.windowScene,
       scene !== ownScene {
      return
    }
    keyboardCaptureSceneDeactivating = deactivating
    emitKeyboardCaptureFocus()
  }

  private func emitKeyboardCaptureFocus() {
    guard let channel = keyboardCaptureChannel else { return }
    let focused = keyboardCaptureWindowFocused()
    guard keyboardCaptureLastFocus != focused else { return }
    keyboardCaptureLastFocus = focused
    channel.invokeMethod("windowFocus", arguments: ["focused": focused])
  }

  private func makeKeyboardCaptureCommands() -> [UIKeyCommand] {
    let tabModifiers: [UIKeyModifierFlags] = [
      [], .shift, .control, [.control, .shift], .alternate, [.alternate, .shift],
    ]
    let arrowModifiers: [UIKeyModifierFlags] = [
      [], .shift, .control, [.control, .shift], .alternate, [.alternate, .shift],
      .command, [.command, .shift],
    ]
    let spaceModifiers: [UIKeyModifierFlags] = [[], .control]
    let arrows = [
      UIKeyCommand.inputUpArrow,
      UIKeyCommand.inputDownArrow,
      UIKeyCommand.inputLeftArrow,
      UIKeyCommand.inputRightArrow,
    ]
    var entries: [(String, [UIKeyModifierFlags])] = [("\t", tabModifiers), (" ", spaceModifiers)]
    for arrow in arrows {
      entries.append((arrow, arrowModifiers))
    }
    var commands: [UIKeyCommand] = []
    for (input, modifierSets) in entries {
      for modifiers in modifierSets {
        let command = UIKeyCommand(
          input: input,
          modifierFlags: modifiers,
          action: #selector(AppDelegate.handleKeyboardCaptureCommand(_:))
        )
        command.wantsPriorityOverSystemBehavior = true
        command.allowsAutomaticLocalization = false
        command.allowsAutomaticMirroring = false
        commands.append(command)
      }
    }
    return commands
  }

  /// UIKeyboardHIDUsage code and base character of a capture command's input.
  private static func keyboardCaptureKey(for input: String) -> (code: Int, char: String)? {
    switch input {
    case "\t":
      return (UIKeyboardHIDUsage.keyboardTab.rawValue, "\t")
    case " ":
      return (UIKeyboardHIDUsage.keyboardSpacebar.rawValue, " ")
    case UIKeyCommand.inputUpArrow:
      return (UIKeyboardHIDUsage.keyboardUpArrow.rawValue, "")
    case UIKeyCommand.inputDownArrow:
      return (UIKeyboardHIDUsage.keyboardDownArrow.rawValue, "")
    case UIKeyCommand.inputLeftArrow:
      return (UIKeyboardHIDUsage.keyboardLeftArrow.rawValue, "")
    case UIKeyCommand.inputRightArrow:
      return (UIKeyboardHIDUsage.keyboardRightArrow.rawValue, "")
    default:
      return nil
    }
  }

  /// Queried by UIKit for every hardware key press, so arming takes effect at once.
  override var keyCommands: [UIKeyCommand]? {
    let inherited = super.keyCommands
    guard keyboardCaptureArmed, keyboardCaptureWindowFocused() else {
      return inherited
    }
    guard let inherited = inherited, !inherited.isEmpty else {
      return keyboardCaptureCommands
    }
    return inherited + keyboardCaptureCommands
  }

  @objc private func handleKeyboardCaptureCommand(_ sender: UIKeyCommand) {
    guard keyboardCaptureArmed,
          keyboardCaptureWindowFocused(),
          let channel = keyboardCaptureChannel,
          let input = sender.input,
          let key = Self.keyboardCaptureKey(for: input) else {
      return
    }
    // Key commands report presses only (repeats fire again), so each one is a
    // complete tap; modifiers held around it already reached Flutter normally.
    for down in [true, false] {
      channel.invokeMethod("key", arguments: [
        "platform": "ios",
        "down": down,
        "code": key.code,
        "scan": 0,
        "extended": false,
        "char": key.char,
      ])
    }
  }

  private func setupMcpNativeBridgeChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "atermius/mcp_native",
      binaryMessenger: messenger
    )
    AtermiusNativeMcpBridge.shared.attach(channel: channel)
  }

  deinit {
    for observer in keyboardCaptureObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    endSshBackgroundTask()
    for leaseId in Array(transferTasks.keys) {
      releaseTransferLease(leaseId)
    }
  }
}

/// 面向未来 Apple Intelligence / App Intents 与 Siri 快捷指令的无端口原生 MCP 网关桥接。
///
/// 保持无本地 HTTP 端口监听，所有工具发现与调用直接透传给 Dart 侧受 [McpAccessPolicy] 约束的
/// `atermius/mcp_native` 通道，在未解锁工作区或越权调用时自动遵循应用内访问策略。
@MainActor
final class AtermiusNativeMcpBridge {
  static let shared = AtermiusNativeMcpBridge()

  private var channel: FlutterMethodChannel?

  private init() {}

  func attach(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  var isAttached: Bool {
    channel != nil
  }

  func status(completion: @escaping ([String: Any]?, Error?) -> Void) {
    invoke(method: "status", arguments: nil, completion: completion)
  }

  func discover(completion: @escaping ([String: Any]?, Error?) -> Void) {
    invoke(method: "discover", arguments: nil, completion: completion)
  }

  func listTools(completion: @escaping ([[String: Any]]?, Error?) -> Void) {
    invoke(method: "listTools", arguments: nil) { payload, error in
      if let error = error {
        completion(nil, error)
        return
      }
      let tools = payload?["tools"] as? [[String: Any]] ?? []
      completion(tools, nil)
    }
  }

  func callTool(
    name: String,
    arguments: [String: Any] = [:],
    completion: @escaping ([String: Any]?, Error?) -> Void
  ) {
    invoke(
      method: "callTool",
      arguments: ["name": name, "arguments": arguments],
      completion: completion
    )
  }

  private func invoke(
    method: String,
    arguments: Any?,
    completion: @escaping ([String: Any]?, Error?) -> Void
  ) {
    guard let channel = channel else {
      completion(
        nil,
        NSError(
          domain: "com.atermius.ios.mcp",
          code: 503,
          userInfo: [NSLocalizedDescriptionKey: "Native MCP bridge is not attached."]
        )
      )
      return
    }
    channel.invokeMethod(method, arguments: arguments) { result in
      if let err = result as? FlutterError {
        completion(
          nil,
          NSError(
            domain: "com.atermius.ios.mcp",
            code: 403,
            userInfo: [
              NSLocalizedDescriptionKey: err.message ?? err.code,
              "mcpErrorCode": err.code,
            ]
          )
        )
        return
      }
      if (result as AnyObject) === FlutterMethodNotImplemented {
        completion(
          nil,
          NSError(
            domain: "com.atermius.ios.mcp",
            code: 501,
            userInfo: [NSLocalizedDescriptionKey: "Native MCP method not implemented: \(method)"]
          )
        )
        return
      }
      completion(result as? [String: Any], nil)
    }
  }
}
