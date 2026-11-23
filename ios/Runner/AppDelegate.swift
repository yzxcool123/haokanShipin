import AVFoundation
import Flutter
import MediaPlayer
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    DeviceStorageChannel.register(with: engineBridge.applicationRegistrar.messenger())
    DownloadKeepAliveChannel.register(with: engineBridge.applicationRegistrar.messenger())
  }
}

private enum DownloadKeepAliveChannel {
  static let name = "haokan_shipin/download_keep_alive"
  private static var enabled = false
  private static var player: AVAudioPlayer?
  private static var sessionActive = false
  private static var observersReady = false

  static func register(with messenger: FlutterBinaryMessenger) {
    installObservers()
    let channel = FlutterMethodChannel(name: name, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "setEnabled":
        let args = call.arguments as? [String: Any]
        let value = args?["enabled"] as? Bool ?? false
        setEnabled(value)
        result(true)
      case "ensureNotificationPermission", "start", "stop":
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func installObservers() {
    guard !observersReady else { return }
    observersReady = true
    let center = NotificationCenter.default
    center.addObserver(
      forName: UIApplication.didEnterBackgroundNotification,
      object: nil,
      queue: .main
    ) { _ in
      if enabled { startIfNeeded() }
    }
    center.addObserver(
      forName: UIApplication.willEnterForegroundNotification,
      object: nil,
      queue: .main
    ) { _ in
      stopIfNeeded()
    }
    center.addObserver(
      forName: UIScene.didEnterBackgroundNotification,
      object: nil,
      queue: .main
    ) { _ in
      if enabled { startIfNeeded() }
    }
    center.addObserver(
      forName: UIScene.willEnterForegroundNotification,
      object: nil,
      queue: .main
    ) { _ in
      stopIfNeeded()
    }
  }

  private static func setEnabled(_ value: Bool) {
    enabled = value
    if value {
      if UIApplication.shared.applicationState != .active {
        startIfNeeded()
      }
    } else {
      stopIfNeeded()
    }
  }

  private static func startIfNeeded() {
    guard enabled else { return }
    if player?.isPlaying == true, sessionActive { return }
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try session.setActive(true)
      sessionActive = true
      if player == nil {
        let audio = try AVAudioPlayer(data: silentWav())
        audio.numberOfLoops = -1
        audio.volume = 0
        audio.prepareToPlay()
        player = audio
      }
      player?.play()
      MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    } catch {
      sessionActive = false
      player?.stop()
      player = nil
    }
  }

  private static func stopIfNeeded() {
    player?.stop()
    player = nil
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    if sessionActive {
      try? AVAudioSession.sharedInstance().setActive(
        false,
        options: [.notifyOthersOnDeactivation]
      )
      sessionActive = false
    }
  }

  private static func silentWav() -> Data {
    let sampleRate: UInt32 = 8000
    let samples: UInt32 = 8000
    let dataSize = samples * 2
    var data = Data()
    func appendString(_ value: String) {
      data.append(contentsOf: value.utf8)
    }
    func appendU32(_ value: UInt32) {
      var little = value.littleEndian
      data.append(Data(bytes: &little, count: 4))
    }
    func appendU16(_ value: UInt16) {
      var little = value.littleEndian
      data.append(Data(bytes: &little, count: 2))
    }
    appendString("RIFF")
    appendU32(36 + dataSize)
    appendString("WAVE")
    appendString("fmt ")
    appendU32(16)
    appendU16(1)
    appendU16(1)
    appendU32(sampleRate)
    appendU32(sampleRate * 2)
    appendU16(2)
    appendU16(16)
    appendString("data")
    appendU32(dataSize)
    data.append(Data(count: Int(dataSize)))
    return data
  }
}

private enum DeviceStorageChannel {
  static let name = "haokan_shipin/device_storage"

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: name, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "getStorageInfo" else {
        result(FlutterMethodNotImplemented)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let info = try collectStorageInfo()
          DispatchQueue.main.async { result(info) }
        } catch {
          DispatchQueue.main.async {
            result(
              FlutterError(
                code: "storage_unavailable",
                message: error.localizedDescription,
                details: nil
              )
            )
          }
        }
      }
    }
  }

  private static func collectStorageInfo() throws -> [String: Any] {
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    let values = try home.resourceValues(forKeys: [
      .volumeTotalCapacityKey,
      .volumeAvailableCapacityForImportantUsageKey,
      .volumeAvailableCapacityKey,
    ])
    guard let total = values.volumeTotalCapacity, total > 0 else {
      throw DeviceStorageError.unavailable
    }
    let available: Int64
    if let important = values.volumeAvailableCapacityForImportantUsage, important >= 0 {
      available = important
    } else if let free = values.volumeAvailableCapacity, free >= 0 {
      available = Int64(free)
    } else {
      throw DeviceStorageError.unavailable
    }

    let appDataBytes = allocatedSize(of: home)
    let packageBytes = allocatedSize(of: Bundle.main.bundleURL)
    return [
      "totalBytes": Int64(total),
      "availableBytes": available,
      "appBytes": appDataBytes + packageBytes,
      "appDataBytes": appDataBytes,
      "packageBytes": packageBytes,
      "includesPackage": true,
    ]
  }

  private static func allocatedSize(of url: URL) -> Int64 {
    let keys: [URLResourceKey] = [
      .isRegularFileKey,
      .isDirectoryKey,
      .isSymbolicLinkKey,
      .totalFileAllocatedSizeKey,
      .fileAllocatedSizeKey,
    ]
    if let values = try? url.resourceValues(forKeys: Set(keys)),
       values.isRegularFile == true {
      return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
    }

    let enumerator = FileManager.default.enumerator(
      at: url,
      includingPropertiesForKeys: keys,
      options: [],
      errorHandler: { _, _ in true }
    )
    var total: Int64 = 0
    while let file = enumerator?.nextObject() as? URL {
      guard let values = try? file.resourceValues(forKeys: Set(keys)) else { continue }
      if values.isSymbolicLink == true { continue }
      if values.isRegularFile == true {
        total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
      }
    }
    return total
  }
}

private enum DeviceStorageError: LocalizedError {
  case unavailable

  var errorDescription: String? {
    "无法读取存储空间"
  }
}
