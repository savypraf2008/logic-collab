import AVFoundation
import CollabProtocol
@testable import DAWAudio

/// Test-side "recorder" with the shape of AVAudioEngine's input that the hardware
/// tests use, but backed by the app's Core Audio capture (DeviceAudioCapture), so
/// the tests aren't knocked over by device reconfiguration the way engines are.
final class TestInput {
    final class Node {
        fileprivate var deviceID = AudioDeviceID(0)
        fileprivate var tap: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
        var auAudioUnit: Node { self }
        /// DeviceAudioCapture timestamps already remove input latency.
        var presentationLatency: Double { 0 }
        func setDeviceID(_ id: AudioDeviceID) throws { deviceID = id }
        func inputFormat(forBus: Int) -> AVAudioFormat {
            let ch = AudioDevices.inputs.first { $0.id == deviceID }?.inputChannels ?? 2
            let rate = DeviceAudioCapture.sampleRate(deviceID)
            if ch <= 2 { return AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(ch))! }
            return AVAudioFormat(standardFormatWithSampleRate: rate,
                                 channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(ch))!)
        }
        func installTap(onBus: Int, bufferSize: Int, format: AVAudioFormat?, block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
            tap = block
        }
    }

    let inputNode = Node()
    private let capture = DeviceAudioCapture()

    func start() throws {
        guard let device = AudioDevices.inputs.first(where: { $0.id == inputNode.deviceID }) else { throw CocoaError(.fileNoSuchFile) }
        let node = inputNode
        capture.onBuffer = { buf, t in node.tap?(buf, AVAudioTime(hostTime: HostClock.machTime(fromSeconds: t))) }
        try capture.start(device: device, native: true)
    }

    func stop() { capture.stop() }
}
