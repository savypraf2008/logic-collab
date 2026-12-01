import CollabProtocol
import CoreGraphics
@testable import RemoteInput
import XCTest

final class CollabProtocolTests: XCTestCase {
    func testControlMessageRoundTrip() throws {
        let msg = ControlMessage.input(.key(keyCode: 0x01, isDown: true, modifiers: [.command, .shift]))
        let data = try WireCoder.encode(msg)
        XCTAssertEqual(try WireCoder.decode(ControlMessage.self, from: data), msg)
    }

    func testRoomCodeNormalize() {
        XCTAssertEqual(RoomCode.normalize("k7q m2x"), "K7Q-M2X")
        XCTAssertNil(RoomCode.normalize("abc"))
        XCTAssertNotNil(RoomCode.normalize(RoomCode.generate()))
    }

    func testSDPMungerForcesStereoOnExistingFmtp() {
        let sdp = [
            "m=audio 9 UDP/TLS/RTP/SAVPF 111",
            "a=rtpmap:111 opus/48000/2",
            "a=fmtp:111 minptime=10;useinbandfec=1",
        ].joined(separator: "\r\n")
        let out = SDPMunger.enableHighQualityStereoOpus(sdp)
        XCTAssertTrue(out.contains("stereo=1"))
        XCTAssertTrue(out.contains("maxaveragebitrate=510000"))
        XCTAssertTrue(out.contains("usedtx=0"))
        XCTAssertEqual(out.components(separatedBy: "a=fmtp:111").count, 2, "should not duplicate fmtp")
    }

    func testSDPMungerInsertsMissingFmtp() {
        let sdp = "a=rtpmap:111 opus/48000/2\na=rtcp-fb:111 transport-cc"
        let out = SDPMunger.enableHighQualityStereoOpus(sdp)
        XCTAssertTrue(out.contains("a=fmtp:111 "))
    }

    func testInjectorMapsNormalizedCoordinates() {
        let injector = InputInjector(targetRect: CGRect(x: 100, y: 50, width: 1000, height: 500))
        XCTAssertEqual(injector.point(0.5, 0.5), CGPoint(x: 600, y: 300))
        XCTAssertEqual(injector.point(2, -1), CGPoint(x: 1100, y: 50), "clamped to target")
    }

    func testModifierFlags() {
        let f = InputInjector.cgFlags([.command, .option])
        XCTAssertTrue(f.contains(.maskCommand))
        XCTAssertTrue(f.contains(.maskAlternate))
        XCTAssertFalse(f.contains(.maskShift))
    }
}
