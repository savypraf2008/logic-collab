import AVFoundation

/// When one engine switches device, Core Audio reconfigures that device and
/// other AVAudioEngines using it get stopped, and come back on the *default*
/// device (AVAudioEngineConfigurationChange). This re-applies the engine's own
/// device + channel map and restarts it, so live feeds and captures keep going.
final class EngineKeepAlive {
    private var token: NSObjectProtocol?

    init(_ engine: AVAudioEngine, restore: @escaping () -> Void, shouldRun: @escaping () -> Bool) {
        token = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                       object: engine, queue: nil) { [weak engine] _ in
            guard let engine, shouldRun() else { return }
            engine.stop()
            restore()
            engine.prepare()
            try? engine.start()
        }
    }

    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}
