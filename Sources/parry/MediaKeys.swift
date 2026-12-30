import MediaPlayer

/// Play, pause, next and previous on the keyboard, on headphones and in Control Center. macOS sends them to the app
/// that started to play last.
@MainActor final class MediaKeys {
    static let actions: [KeyPath<MPRemoteCommandCenter, MPRemoteCommand>: @MainActor (Reader) -> Void] = [
        \.togglePlayPauseCommand: { $0.press(.playPause) },
        // Headphones can ask for what is already the case.
        \.playCommand: { if $0.isPaused { $0.press(.playPause) } },
        \.pauseCommand: { if !$0.isPaused { $0.press(.playPause) } },
        \.nextTrackCommand: { $0.press(.next) },
        \.previousTrackCommand: { $0.press(.previous) },
    ]
    private let reader: Reader
    private(set) var targets: [(command: MPRemoteCommand, target: Any)] = []

    init(reader: Reader) { self.reader = reader }

    func update() {
        let state = reader.playback
        // When the Mac goes to sleep, a hover reading is paused although nobody asked to keep it.
        guard state == .playing || !targets.isEmpty else { return }
        let info = MPNowPlayingInfoCenter.default()
        if targets.isEmpty {
            targets = Self.actions.map { [reader] key, action in
                let command = MPRemoteCommandCenter.shared()[keyPath: key]
                return (command, command.addTarget { _ in
                    Task { @MainActor in action(reader) }
                    return .success
                })
            }
            // The lock screen can show it, so it never says what is read.
            info.nowPlayingInfo = [MPMediaItemPropertyTitle: "parry"]
        } else if state == .stopped {
            // Reporting stopped doesn't give the keys back to the app that had them before.
            for (command, target) in targets { command.removeTarget(target) }
            targets = []
            info.nowPlayingInfo = nil
        }
        info.playbackState = state
    }
}
