// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "CollabKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CollabProtocol", targets: ["CollabProtocol"]),
        .library(name: "HostCapture", targets: ["HostCapture"]),
        .library(name: "RemoteInput", targets: ["RemoteInput"]),
        .library(name: "Transport", targets: ["Transport"]),
        .library(name: "DAWAudio", targets: ["DAWAudio"]),
        .library(name: "Diagnostics", targets: ["Diagnostics"]),
    ],
    dependencies: [
        // Prebuilt Google libwebrtc XCFramework (arm64 + x86_64 macOS slices).
        .package(url: "https://github.com/stasel/WebRTC.git", .upToNextMajor(from: "158.0.0")),
    ],
    targets: [
        // Pure Swift: wire messages for signaling + the control data channel. No platform deps.
        .target(name: "CollabProtocol"),

        // ScreenCaptureKit: 60 FPS window/display video + system/app audio.
        .target(name: "HostCapture", dependencies: ["CollabProtocol"]),

        // CoreGraphics CGEvent injection, Accessibility permission, host-override monitor.
        .target(name: "RemoteInput", dependencies: ["CollabProtocol"]),

        // DAW audio stream (host sender / guest player), lossless take recorder,
        // Core Audio device list, Logic MTC listener.
        .target(name: "DAWAudio", dependencies: ["CollabProtocol"]),

        // Network Check (Wi-Fi, VPN, NAT, UDP latency/jitter/loss, speed) and
        // live connection-quality scoring.
        .target(name: "Diagnostics", linkerSettings: [
            .linkedFramework("CoreWLAN"), .linkedFramework("SystemConfiguration"),
        ]),

        // WebRTC peer connection: screen video, talkback, data channels, invite codes.
        .target(name: "Transport", dependencies: [
            "CollabProtocol",
            .product(name: "WebRTC", package: "WebRTC"),
        ]),

        .testTarget(name: "CollabProtocolTests", dependencies: ["CollabProtocol", "RemoteInput", "DAWAudio", "Diagnostics"]),
        .testTarget(name: "DiagnosticsTests", dependencies: ["Diagnostics"]),
        .testTarget(name: "TransportTests", dependencies: ["Transport", "DAWAudio", "CollabProtocol", "Diagnostics"]),
    ]
)
