import AVFoundation
import Flutter

/// PCM output for remote desktop sound that reaches the app through a gateway
/// (`atermius/pcm_audio`, Dart side `pcm_player_channel.dart`). Signed 16-bit
/// little-endian samples; one engine per id.
final class PcmAudio {
  private final class Output {
    let engine = AVAudioEngine()
    let node = AVAudioPlayerNode()
    let format: AVAudioFormat

    init?(rate: Double, channels: AVAudioChannelCount) {
      guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)
      else { return nil }
      self.format = format
      engine.attach(node)
      engine.connect(node, to: engine.mainMixerNode, format: format)
      guard start() else { return nil }
    }

    /// Also after a change of the output device, which stops the engine.
    @discardableResult
    func start() -> Bool {
      if !engine.isRunning {
        do { try engine.start() } catch { return false }
      }
      // play() raises when the engine is not running.
      if !node.isPlaying { node.play() }
      return true
    }

    func write(_ data: Data) {
      let channels = Int(format.channelCount)
      let frames = data.count / (2 * channels)
      guard frames > 0, start(),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
        let out = buffer.floatChannelData
      else { return }
      buffer.frameLength = AVAudioFrameCount(frames)
      data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
        for frame in 0..<frames {
          for channel in 0..<channels {
            let offset = 2 * (frame * channels + channel)
            let sample = UInt16(raw[offset]) | UInt16(raw[offset + 1]) << 8
            out[channel][frame] = Float(Int16(bitPattern: sample)) / 32768
          }
        }
      }
      node.scheduleBuffer(buffer, completionHandler: nil)
    }

    func flush() {
      node.stop()
      start()
    }

    func close() {
      node.stop()
      engine.stop()
    }
  }

  private let channel: FlutterMethodChannel
  private var outputs: [Int: Output] = [:]
  private var nextId = 0

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "atermius/pcm_audio", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]
    if call.method == "open" {
      guard let rate = arguments["rate"] as? Int, let channels = arguments["channels"] as? Int
      else { return result(nil) }
      // Heard also with the ring switch off, next to other apps' sound.
      let session = AVAudioSession.sharedInstance()
      try? session.setCategory(.playback, options: [.mixWithOthers])
      try? session.setActive(true)
      guard let output = Output(rate: Double(rate), channels: AVAudioChannelCount(channels))
      else { return result(nil) }
      nextId += 1
      outputs[nextId] = output
      return result(nextId)
    }
    guard let id = arguments["id"] as? Int else { return result(nil) }
    switch call.method {
    case "write":
      if let data = arguments["data"] as? FlutterStandardTypedData {
        outputs[id]?.write(data.data)
      }
    case "flush":
      outputs[id]?.flush()
    case "gain":
      outputs[id]?.node.volume = Float(arguments["gain"] as? Double ?? 1)
    case "close":
      outputs.removeValue(forKey: id)?.close()
    default:
      return result(FlutterMethodNotImplemented)
    }
    result(nil)
  }
}
