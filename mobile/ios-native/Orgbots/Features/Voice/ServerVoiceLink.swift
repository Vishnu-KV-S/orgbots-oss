import Foundation
import PipecatClientIOS
import PipecatClientIOSSmallWebrtc

/// What happens on a call with the server's voice, as the call screen needs it.
enum ServerVoiceEvent {
    case connected
    case youStarted, youStopped
    case heard(String, final: Bool)
    case botStarted, botStopped
    case botSaid(String)
    /// How loud the bot and the person are, 0 to 1, about ten times a second.
    case botLevel(Double), youLevel(Double)
    case working(Bool)
    case sent
    case problem(String)
    case dropped
}

/// A voice call through the server (`voice/` on the GPU), over WebRTC.
///
/// The phone only carries audio: the server hears the person (Parakeet), decides when
/// they've finished (Smart Turn), sends it to the bot as a chat message, and speaks the
/// reply as it is written (Kokoro, the robot voice). WebRTC's own echo cancellation
/// keeps the microphone open while the bot speaks, so talking over it interrupts it,
/// on any iPhone.
///
/// The offer goes to Orgbots (`POST /bots/{id}/voice/offer`) with the app's session, as
/// any other request; Orgbots passes it on. Pipecat's RTVI messages on the data
/// channel say who is speaking, what was heard and what the bot is saying.
/// Pipecat's client lives on the main actor and calls its delegate there.
final class ServerVoiceLink: @preconcurrency PipecatClientDelegate {
    private let client: PipecatClient
    private let onEvent: (ServerVoiceEvent) -> Void
    private var closing = false

    init(relays: [ServerVoice.Relay], onEvent: @escaping (ServerVoiceEvent) -> Void) {
        let ice = IceConfig(iceServers: relays.map { IceServer(urls: $0.urls, username: $0.username, credential: $0.credential) })
        client = PipecatClient(options: PipecatClientOptions(transport: SmallWebRTCTransport(iceConfig: ice), enableMic: true, enableCam: false))
        self.onEvent = onEvent
        client.delegate = self
    }

    /// Connect: `offer` is Orgbots' offer endpoint, `headers` the app's session.
    func connect(offer: URL, headers: [String: String], relays: [ServerVoice.Relay]) async throws {
        let ice = IceConfig(iceServers: relays.map { IceServer(urls: $0.urls, username: $0.username, credential: $0.credential) })
        let request = APIRequest(endpoint: offer, headers: headers.map { [$0.key: $0.value] }, timeout: 20)
        try await client.connect(transportParams: SmallWebRTCTransportConnectionParams(webrtcRequestParams: request, iceConfig: ice))
    }

    func setMicrophone(_ on: Bool) {
        client.enableMic(enable: on, completion: nil)
    }

    /// The earpiece, as in a phone call, or the loudspeaker.
    func setEarpiece(_ on: Bool) {
        client.updateMic(micId: MediaDeviceId(id: on ? "earpiece" : "speakerphone"), completion: nil)
    }

    func close() {
        closing = true
        let client = client
        Task {
            try? await client.disconnect()
            client.release()
        }
    }

    private func send(_ event: ServerVoiceEvent) {
        onEvent(event)
    }

    // MARK: PipecatClientDelegate

    func onBotReady(botReadyData: BotReadyData) { send(.connected) }
    func onUserStartedSpeaking() { send(.youStarted) }
    func onUserStoppedSpeaking() { send(.youStopped) }
    func onUserTranscript(data: Transcript) { send(.heard(data.text, final: data.final ?? false)) }
    func onBotStartedSpeaking() { send(.botStarted) }
    func onBotStoppedSpeaking() { send(.botStopped) }
    func onBotTtsText(data: BotTTSText) { send(.botSaid(data.text)) }
    func onServerBotAudioLevel(data: AudioLevelData) { send(.botLevel(data.value)) }
    func onServerUserAudioLevel(data: AudioLevelData) { send(.youLevel(data.value)) }

    func onServerMessage(data: Any) {
        guard let value = data as? Value, case .object(let top) = value,
              case .object(let o)?? = top["orgbots"] else { return }
        func text(_ key: String) -> String? { if case .string(let s)?? = o[key] { return s }; return nil }
        switch text("type") {
        case "working": if case .boolean(let b)?? = o["working"] { send(.working(b)) }
        case "sent": send(.sent)
        case "error", "refused": send(.problem(text("message") ?? "The bot couldn’t take that."))
        default: break
        }
    }

    func onError(message: RTVIMessageInbound) {
        send(.problem("The call had a problem: \(message.data ?? "unknown error")"))
    }

    func onDisconnected() {
        if !closing { send(.dropped) }
    }
}
