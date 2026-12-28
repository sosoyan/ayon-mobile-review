import AVFoundation

/// Decides whether music from other apps goes on. It only stops while a video plays with sound.
///
/// An actor, because the audio system can take a moment to answer.
actor AudioFocus {
    static let shared = AudioFocus()

    private var holders = 0

    /// Muted videos play along with music.
    nonisolated static func prepare() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
    }

    /// Stops music from other apps, and makes videos audible even when the ringer switch is off.
    func take() {
        holders += 1
        guard holders == 1 else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    /// Lets the music go on. Players have to be paused before.
    func giveBack() {
        holders -= 1
        guard holders == 0 else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        Self.prepare()
    }
}
