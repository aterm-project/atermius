import Cocoa
import FlutterMacOS

/// Runner side of `apps/client/lib/platform/native_file_drag_io.dart` on
/// macOS (the same `atermius/file_drag_out` contract as the Windows and Linux
/// runners): dragging remote files out of the window (see FileDragOut.swift).
///
/// The file browser drags entries inside the window with a Flutter `Draggable`;
/// when the pointer leaves the window with the button still held, Dart calls
/// `start` with the local paths the items will have, and this starts an AppKit
/// dragging session of file promises from the Flutter view (AppKit keeps sending
/// the held button's drags to the window that got the mouse-down, so the session
/// starts from the last of them). It calls back `produce` when the receiver asks
/// for the files, `ended` when the drag is over and `finished` once every
/// promise was answered.
///
/// AppKit drags cannot be cancelled from code. When the pointer comes back over
/// the window the drag is reported `reentered`, the system drag image is hidden
/// and the pointer's moves go to Flutter, so the in-window drag goes on; leaving
/// again makes Dart call `start` once more, which takes the same session back.
final class FileDragOutChannel: NSObject {
  static let channelName = "atermius/file_drag_out"

  /// One AppKit dragging session and the Dart drag it currently stands for.
  private final class Drag {
    let session: FileDragOutSession
    var draggingSession: NSDraggingSession?
    /// The Dart drag waiting for `ended`; nil while Flutter has the drag
    /// (after `reentered`).
    var boundId: Int?
    /// The Dart drag `produce` and `finished` go to.
    var dartId: Int
    var paths: [String]
    var running = true

    init(session: FileDragOutSession, id: Int, paths: [String]) {
      self.session = session
      self.boundId = id
      self.dartId = id
      self.paths = paths
    }
  }

  private let channel: FlutterMethodChannel
  private weak var window: NSWindow?
  private weak var viewController: FlutterViewController?
  private var mouseMonitor: Any?
  private var lastMouseEvent: NSEvent?
  /// The drag whose AppKit session is running.
  private var current: Drag?
  /// Every drag until all its promises were answered.
  private var drags: [ObjectIdentifier: Drag] = [:]

  init(messenger: FlutterBinaryMessenger, window: NSWindow, viewController: FlutterViewController) {
    channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    self.window = window
    self.viewController = viewController
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      self.handle(call, result: result)
    }
    mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
      if let self = self, event.window === self.window {
        self.lastMouseEvent = event.type == .leftMouseUp ? nil : event
      }
      return event
    }
  }

  func dispose() {
    channel.setMethodCallHandler(nil)
    if let monitor = mouseMonitor {
      NSEvent.removeMonitor(monitor)
      mouseMonitor = nil
    }
    current = nil
    let pending = Array(drags.values)
    drags.removeAll()
    pending.forEach { $0.session.abandon() }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      result(start(call.arguments as? [String: Any] ?? [:]))
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// `{"id": int, "paths": [String], "directories": [bool]}`: false when no drag
  /// can start (button already released, nothing to drag, a drag running).
  private func start(_ args: [String: Any]) -> Bool {
    guard let id = args["id"] as? Int,
          let paths = (args["paths"] as? [Any])?.compactMap({ $0 as? String }),
          !paths.isEmpty else {
      return false
    }
    let directories = (args["directories"] as? [Any])?.map { ($0 as? Bool) ?? false } ?? []
    let items = paths.enumerated().map { index, path in
      FileDragOutItem(
        name: (path as NSString).lastPathComponent,
        isDirectory: directories.indices.contains(index) ? directories[index] : false
      )
    }

    if let drag = current {
      // The pointer left the window again during the same AppKit drag: it
      // stands for the new Dart drag (same entries, new folder) from now on.
      guard drag.boundId == nil, drag.session.items == items else { return false }
      drag.boundId = id
      drag.dartId = id
      drag.paths = paths
      drag.session.offersCopy = true
      if let draggingSession = drag.draggingSession {
        draggingSession.animatesToStartingPositionsOnCancelOrFail = true
        drag.session.setImagesHidden(false, in: draggingSession)
      }
      return true
    }

    // The hand-off comes a moment after the pointer left the window; a drag
    // only starts while the button is still down.
    guard let window = window, let view = viewController?.view, view.window === window,
          NSEvent.pressedMouseButtons & 1 == 1,
          let event = lastMouseEvent ?? Self.mouseEvent(.leftMouseDragged, at: window.mouseLocationOutsideOfEventStream, in: window) else {
      return false
    }

    // `drags` owns the drag until its last promise was answered.
    weak var owner: Drag?
    let session = FileDragOutSession(
      items: items,
      materialize: { [weak self] done in
        guard let self = self, let drag = owner else {
          done(.failure(FileDragOutError.cancelled))
          return
        }
        self.produce(drag, done: done)
      },
      onFinished: { [weak self] _ in
        guard let self = self, let drag = owner else { return }
        self.drags.removeValue(forKey: ObjectIdentifier(drag))
        self.channel.invokeMethod("finished", arguments: ["id": drag.dartId])
      }
    )
    let drag = Drag(session: session, id: id, paths: paths)
    owner = drag
    session.onMoved = { [weak self, weak drag] screenPoint in
      guard let self = self, let drag = drag else { return }
      self.moved(drag, to: screenPoint)
    }
    session.onEnded = { [weak self, weak drag] screenPoint, operation in
      guard let self = self, let drag = drag else { return }
      self.ended(drag, at: screenPoint, operation: operation)
    }
    drags[ObjectIdentifier(drag)] = drag
    current = drag

    let point = view.convert(event.locationInWindow, from: nil)
    let draggingItems = session.makeDraggingItems(around: point, in: view)
    let draggingSession = view.beginDraggingSession(with: draggingItems, event: event, source: session)
    draggingSession.draggingFormation = .pile
    draggingSession.animatesToStartingPositionsOnCancelOrFail = true
    drag.draggingSession = draggingSession
    return true
  }

  /// The receiver asked for the files: Dart downloads every item to its path.
  private func produce(_ drag: Drag, done: @escaping (Result<[URL], Error>) -> Void) {
    let paths = drag.paths
    channel.invokeMethod("produce", arguments: ["id": drag.dartId]) { reply in
      if (reply as? Bool) == true {
        done(.success(paths.map { URL(fileURLWithPath: $0) }))
      } else if let error = reply as? FlutterError {
        done(.failure(FileDragOutError.materializeFailed(error.message ?? error.code)))
      } else {
        done(.failure(FileDragOutError.materializeFailed("The download did not complete.")))
      }
    }
  }

  // MARK: Pointer hand-over between AppKit and Flutter

  /// True when `screenPoint` is over this window's content (a little inside its
  /// edge, so the hand-off at the edge does not bounce) with no window above it.
  private func isOverWindow(_ screenPoint: NSPoint) -> Bool {
    guard let window = window, window.isVisible, !window.isMiniaturized,
          let content = window.contentView else { return false }
    let location = window.convertPoint(fromScreen: screenPoint)
    guard content.frame.insetBy(dx: 2, dy: 2).contains(location) else { return false }
    return !Self.isCovered(screenPoint, above: window)
  }

  /// Whether an ordinary window in front of `window` contains `screenPoint`.
  /// Only normal-level windows count: the drag image itself, the Dock and the
  /// menu bar sit on higher levels.
  static func isCovered(_ screenPoint: NSPoint, above window: NSWindow) -> Bool {
    guard window.windowNumber > 0,
          let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenAboveWindow, .excludeDesktopElements],
            CGWindowID(window.windowNumber)
          ) as? [[String: Any]] else {
      return false
    }
    // Window list bounds have their origin at the top left of the main display.
    let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
    let point = CGPoint(x: screenPoint.x, y: mainHeight - screenPoint.y)
    for entry in list {
      guard (entry[kCGWindowLayer as String] as? Int) == 0,
            ((entry[kCGWindowAlpha as String] as? Double) ?? 1) > 0,
            let raw = entry[kCGWindowBounds as String] as? NSDictionary,
            let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary) else {
        continue
      }
      if bounds.contains(point) {
        return true
      }
    }
    return false
  }

  private func moved(_ drag: Drag, to screenPoint: NSPoint) {
    guard drag.running else { return }
    if let id = drag.boundId {
      guard isOverWindow(screenPoint) else { return }
      // Back over the window with the button held: the in-window drag goes on.
      drag.boundId = nil
      drag.session.offersCopy = false
      if let draggingSession = drag.draggingSession {
        // Flutter draws the drag now; a release here is no failed drop.
        draggingSession.animatesToStartingPositionsOnCancelOrFail = false
        drag.session.setImagesHidden(true, in: draggingSession)
      }
      channel.invokeMethod("ended", arguments: ["id": id, "result": "reentered"])
    }
    // Flutter follows the pointer while it has the drag, also out of the window
    // again (where Dart hands it back with `start`).
    forward(.leftMouseDragged, at: screenPoint)
  }

  private func ended(_ drag: Drag, at screenPoint: NSPoint, operation: NSDragOperation) {
    drag.running = false
    drag.draggingSession = nil
    if current === drag {
      current = nil
    }
    lastMouseEvent = nil
    // Esc (or the system) ends a drag with the button still held; only a
    // release drops.
    let escaped = NSApp.currentEvent.map { $0.type == .keyDown && $0.keyCode == 53 } ?? false
    let released = NSEvent.pressedMouseButtons & 1 == 0 && !escaped
    // The dragging session swallowed the button release; Flutter still sees
    // the pointer down.
    if let id = drag.boundId {
      channel.invokeMethod("ended", arguments: ["id": id, "result": operation.isEmpty ? "cancelled" : "dropped"])
      // End the in-window drag where no target is.
      forward(.leftMouseUp, at: screenPoint, avoidingWindow: true)
    } else {
      // Flutter had the drag: it drops where the button was released, and
      // nowhere when the drag was cancelled.
      forward(.leftMouseUp, at: screenPoint, avoidingWindow: !released)
    }
  }

  private func forward(_ type: NSEvent.EventType, at screenPoint: NSPoint, avoidingWindow: Bool = false) {
    guard let window = window, let controller = viewController else { return }
    var location = window.convertPoint(fromScreen: screenPoint)
    if avoidingWindow, let content = window.contentView, content.frame.contains(location) {
      location = NSPoint(x: content.frame.minX - 10_000, y: content.frame.minY - 10_000)
    }
    guard let event = Self.mouseEvent(type, at: location, in: window) else { return }
    // Through the Flutter view, like a real event: it passes mouse events up
    // the responder chain to whatever handles them (the view controller).
    if type == .leftMouseUp {
      controller.view.mouseUp(with: event)
    } else {
      controller.view.mouseDragged(with: event)
    }
  }

  private static func mouseEvent(_ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow) -> NSEvent? {
    return NSEvent.mouseEvent(
      with: type,
      location: location,
      modifierFlags: NSEvent.modifierFlags,
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber,
      context: nil,
      eventNumber: 0,
      clickCount: 1,
      pressure: type == .leftMouseUp ? 0 : 1
    )
  }
}
