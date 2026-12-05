import AVFoundation
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var voiceAudioBridge: VoiceAudioBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if #available(iOS 10.0, *) {
      UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "EvenBillVoiceAudio")?.messenger() {
      let bridge = VoiceAudioBridge()
      bridge.attach(messenger: messenger)
      voiceAudioBridge = bridge
    }
  }

  override func applicationWillTerminate(_ application: UIApplication) {
    voiceAudioBridge?.stop()
    voiceAudioBridge = nil
    super.applicationWillTerminate(application)
  }
}

final class VoiceAudioBridge: NSObject, FlutterStreamHandler {
  private let queue = DispatchQueue(label: "com.evenbill.voice_audio")
  private var eventSink: FlutterEventSink?
  private var engine: AVAudioEngine?
  private var playerNode: AVAudioPlayerNode?
  private var playbackFormat: AVAudioFormat?
  private var converter: AVAudioConverter?
  private var targetInputFormat: AVAudioFormat?
  private var running = false
  private var isMuted = false

  func attach(messenger: FlutterBinaryMessenger) {
    let methodChannel = FlutterMethodChannel(
      name: "com.evenbill.evenbill/voice_audio",
      binaryMessenger: messenger
    )
    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "start":
        let inRate = (args?["inputSampleRate"] as? NSNumber)?.doubleValue ?? 16000
        let outRate = (args?["outputSampleRate"] as? NSNumber)?.doubleValue ?? 24000
        let speakerOn = (args?["speakerOn"] as? Bool) ?? true
        do {
          try self.start(inputSampleRate: inRate, outputSampleRate: outRate, speakerOn: speakerOn)
          result(null)
        } catch {
          result(FlutterError(code: "AUDIO_START_FAILED", message: error.localizedDescription, details: nil))
        }
      case "writeAudio":
        if let typed = args?["bytes"] as? FlutterStandardTypedData {
          self.writeAudio(data: typed.data)
        }
        result(nil)
      case "flushOutput":
        self.flushOutput()
        result(nil)
      case "setMuted":
        self.isMuted = (args?["muted"] as? Bool) ?? false
        result(nil)
      case "setSpeakerphone":
        let enabled = (args?["enabled"] as? Bool) ?? true
        self.applySpeakerphone(enabled)
        result(nil)
      case "stop":
        self.stop()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let eventChannel = FlutterEventChannel(
      name: "com.evenbill.evenbill/voice_audio_stream",
      binaryMessenger: messenger
    )
    eventChannel.setStreamHandler(self)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  private func start(inputSampleRate: Double, outputSampleRate: Double, speakerOn: Bool) throws {
    stop()

    let session = AVAudioSession.sharedInstance()
    try session.setCategory(
      .playAndRecord,
      mode: .voiceChat,
      options: [.defaultToSpeaker, .allowBluetooth]
    )
    try session.setPreferredSampleRate(inputSampleRate)
    try session.setActive(true)
    applySpeakerphone(speakerOn)

    let engine = AVAudioEngine()
    let inputNode = engine.inputNode
    let hwInputFormat = inputNode.outputFormat(forBus: 0)
    guard hwInputFormat.channelCount > 0, hwInputFormat.sampleRate > 0 else {
      throw NSError(
        domain: "EvenBillVoiceAudio",
        code: -1,
        userInfo: [NSLocalizedDescriptionKey: "No hardware microphone input available."]
      )
    }

    guard let inPcm16 = AVAudioFormat(
      commonFormat: .pcmFormatInt16,
      sampleRate: inputSampleRate,
      channels: 1,
      interleaved: true
    ),
    let outFloat32 = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: outputSampleRate,
      channels: 1,
      interleaved: false
    ),
    let audioConverter = AVAudioConverter(from: hwInputFormat, to: inPcm16) else {
      throw NSError(
        domain: "EvenBillVoiceAudio",
        code: -2,
        userInfo: [NSLocalizedDescriptionKey: "Unable to configure audio format converter."]
      )
    }

    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: outFloat32)

    targetInputFormat = inPcm16
    playbackFormat = outFloat32
    converter = audioConverter
    self.playerNode = player
    self.engine = engine
    isMuted = false
    running = true

    inputNode.installTap(onBus: 0, bufferSize: 2048, format: hwInputFormat) { [weak self] buffer, _ in
      self?.handleInputBuffer(buffer)
    }

    engine.prepare()
    try engine.start()
    player.play()
  }

  private func handleInputBuffer(_ buffer: AVAudioPCMBuffer) {
    guard running, !isMuted, let converter, let targetInputFormat else { return }
    let ratio = targetInputFormat.sampleRate / buffer.format.sampleRate
    let outCapacity = max(1, AVAudioFrameCount(Double(buffer.frameLength) * ratio + 16))
    guard let converted = AVAudioPCMBuffer(pcmFormat: targetInputFormat, frameCapacity: outCapacity) else {
      return
    }

    var fedInput = false
    var error: NSError?
    let status = converter.convert(to: converted, error: &error) { _, outStatus in
      if fedInput {
        outStatus.pointee = .noDataNow
        return nil
      }
      fedInput = true
      outStatus.pointee = .haveData
      return buffer
    }

    guard status != .error, error == nil, converted.frameLength > 0,
          let int16Ptr = converted.int16ChannelData else {
      return
    }

    let byteCount = Int(converted.frameLength) * MemoryLayout<Int16>.size
    let pcmData = Data(bytes: int16Ptr[0], count: byteCount)
    DispatchQueue.main.async { [weak self] in
      guard let self, self.running else { return }
      self.eventSink?(FlutterStandardTypedData(bytes: pcmData))
    }
  }

  private func writeAudio(data: Data) {
    queue.async { [weak self] in
      guard let self, self.running,
            let player = self.playerNode,
            let format = self.playbackFormat else { return }
      let sampleCount = data.count / MemoryLayout<Int16>.size
      guard sampleCount > 0,
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)),
            let floatPtr = buf.floatChannelData else { return }

      buf.frameLength = AVAudioFrameCount(sampleCount)
      data.withUnsafeBytes { raw in
        guard let base = raw.bindMemory(to: Int16.self).baseAddress else { return }
        for i in 0..<sampleCount {
          let sample = Int16(littleEndian: base[i])
          floatPtr[0][i] = Float(sample) / 32768.0
        }
      }
      player.scheduleBuffer(buf, completionHandler: nil)
    }
  }

  private func flushOutput() {
    queue.async { [weak self] in
      guard let self, let player = self.playerNode else { return }
      player.stop()
      if self.running {
        player.play()
      }
    }
  }

  private func applySpeakerphone(_ enabled: Bool) {
    let session = AVAudioSession.sharedInstance()
    try? session.overrideOutputAudioPort(enabled ? .speaker : .none)
  }

  func stop() {
    running = false
    isMuted = false
    engine?.inputNode.removeTap(onBus: 0)
    playerNode?.stop()
    engine?.stop()
    engine = nil
    playerNode = nil
    converter = nil
    targetInputFormat = nil
    playbackFormat = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}
