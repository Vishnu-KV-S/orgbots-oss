import AVFoundation
import Darwin
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var speaker: Speaker?
  private var glass: GlassSetting?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "OrgbotsSpeaker") {
      speaker = Speaker(messenger: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "OrgbotsGlass") {
      glass = GlassSetting(messenger: registrar.messenger())
    }
  }
}

/// Reads a bot's replies aloud in a voice chat, on the `orgbots/speech` channel:
/// `speak` answers once the words have been said (or cut short), `stop` cuts them short,
/// and `voices` lists the phone's voices. The phone's own synthesizer, so nothing leaves it.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
  private let synthesizer = AVSpeechSynthesizer()
  private let channel: FlutterMethodChannel
  /// The `speak` call waiting for its words to finish, with the words it is waiting on.
  private var pending: (utterance: AVSpeechUtterance, result: FlutterResult)?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "orgbots/speech", binaryMessenger: messenger)
    super.init()
    synthesizer.delegate = self
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "speak":
      let args = call.arguments as? [String: Any] ?? [:]
      guard let text = args["text"] as? String, !text.isEmpty else { return result(nil) }
      // Whatever is still being said stops, rather than queueing this behind it.
      finish()
      synthesizer.stopSpeaking(at: .immediate)
      // Out of the speaker at full volume: the recognizer leaves the session set up for
      // recording, which would play through the earpiece.
      let session = AVAudioSession.sharedInstance()
      try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
      try? session.setActive(true)
      let utterance = AVSpeechUtterance(string: text)
      if let id = args["voice"] as? String, let voice = AVSpeechSynthesisVoice(identifier: id) {
        utterance.voice = voice
      } else {
        utterance.voice = AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first)
      }
      pending = (utterance, result)
      synthesizer.speak(utterance)
    case "stop":
      synthesizer.stopSpeaking(at: .immediate)
      finish()
      result(nil)
    case "voices":
      result(
        AVSpeechSynthesisVoice.speechVoices().map {
          ["id": $0.identifier, "name": $0.name, "locale": $0.language]
        })
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Answers the waiting call; with [utterance], only if those are the words it waits on,
  /// so an older utterance ending late can't answer a newer call.
  private func finish(_ utterance: AVSpeechUtterance? = nil) {
    guard let done = pending, utterance == nil || done.utterance === utterance else { return }
    pending = nil
    done.result(nil)
  }

  func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    finish(utterance)
  }

  func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    finish(utterance)
  }
}

/// The phone's Liquid Glass settings, on the `orgbots/glass` channel, so the app's glass
/// looks as the person chose: the Clear-to-Tinted slider (Display & Brightness), and
/// Reduce Transparency (Accessibility). `read` answers `{tint, reduce}`; `changed` is
/// sent with the same whenever either changes, and on coming back from Settings.
///
/// UIKit's own glass follows the slider by itself, but no public API tells an app where
/// it is. This reads it through UIKit's private `UIViewGlassGetTintAmount`, looked up at
/// run time: on a system without it, `tint` is null and the app uses iOS's default.
/// Private API, so it can cost an App Store review; builds installed directly are fine.
final class GlassSetting: NSObject {
  private let channel: FlutterMethodChannel
  private var observers: [NSObjectProtocol] = []

  private typealias Getter = @convention(c) () -> Unmanaged<AnyObject>?
  /// `RTLD_DEFAULT`: every image loaded in the process.
  private static let everyImage = UnsafeMutableRawPointer(bitPattern: -2)

  private static let getter: Getter? = dlsym(everyImage, "UIViewGlassGetTintAmount").map {
    unsafeBitCast($0, to: Getter.self)
  }

  /// Posted by UIKit when the slider moves. The symbol is an `NSString * const`.
  private static let didChange: Notification.Name? = {
    guard let pointer = dlsym(everyImage, "UIViewGlassTintAmountDidChangeNotification") else {
      return nil
    }
    let name = pointer.assumingMemoryBound(to: Unmanaged<NSString>?.self).pointee
    return name.map { Notification.Name($0.takeUnretainedValue() as String) }
  }()

  /// 0 at Clear, 0.5 in the middle, 1 at Tinted; nil where the system has no slider.
  private static var tint: Double? {
    // The getter follows the get rule: the object is not ours to release.
    guard let number = getter?()?.takeUnretainedValue() as? NSNumber else { return nil }
    let value = number.doubleValue
    return value.isFinite ? value : nil
  }

  private var state: [String: Any] {
    [
      "tint": GlassSetting.tint.map { $0 as Any } ?? NSNull(),
      "reduce": UIAccessibility.isReduceTransparencyEnabled,
    ]
  }

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "orgbots/glass", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, call.method == "read" else { return result(FlutterMethodNotImplemented) }
      result(self.state)
    }
    let names: [Notification.Name?] = [
      GlassSetting.didChange,
      UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      UIApplication.didBecomeActiveNotification,
    ]
    for name in names.compactMap({ $0 }) {
      observers.append(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
          [weak self] _ in
          guard let self else { return }
          self.channel.invokeMethod("changed", arguments: self.state)
        })
    }
  }

  deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
  }
}
