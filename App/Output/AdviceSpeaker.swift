import AVFoundation
import Foundation
import UserNotifications

@MainActor
final class AdviceSpeaker: NSObject, ObservableObject {
    private let synthesizer = AVSpeechSynthesizer()
    private var lastSpokenUci: String = ""
    private var notificationRequested = false

    func requestPermissionsIfNeeded() {
        guard !notificationRequested else { return }
        notificationRequested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    func announce(uci: String, notation: String, speechText: String,
                  enabled: Bool, notify: Bool, scoreText: String) {
        guard enabled || notify else { return }
        if uci == lastSpokenUci { return }
        lastSpokenUci = uci
        activateAudioSession()

        if enabled {
            if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
            let utterance = AVSpeechUtterance(string: speechText)
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
            utterance.rate = 0.50
            synthesizer.speak(utterance)
        }

        if notify {
            let content = UNMutableNotificationContent()
            content.title = "正招：\(notation)"
            content.body = "\(scoreText) · 点击返回棋盘详情"
            content.sound = .default
            let request = UNNotificationRequest(identifier: "xiangqi-latest-advice",
                                                content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }

    func resetLastSpoken() {
        lastSpokenUci = ""
    }
}
