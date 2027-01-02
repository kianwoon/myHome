// swift-tools-version:5.9
// baseline-guard:allow new package scaffold, no prior baseline

import PackageDescription

let package = Package(
    name: "MyHomeApp",
    platforms: [
        // OS 26 and later only: Liquid Glass is used directly, with no older fallbacks.
        .macOS("26.0"),
        .iOS("26.0")
    ],
    products: [
        .executable(name: "MyHomeApp", targets: ["MyHomeApp"]),
        // Library product so the Xcode app target (MyHome.xcodeproj, generated
        // from project.yml) can depend on the same core the SwiftPM app uses.
        .library(name: "MyHomeCore", targets: ["MyHomeCore"]),
        // Tuya mobile App API client (Foundation + CryptoKit + Security, and the
        // pure PlugTimer rules) so an iOS app can control devices without the bridge.
        .library(name: "TuyaCloud", targets: ["TuyaCloud"]),
        // Briturn cloud lights client (Foundation + CryptoKit + Security only),
        // shared by the Mac core and the iOS app. Config is injected by the host.
        .library(name: "BriturnCloud", targets: ["BriturnCloud"]),
        // Bluetooth (CoreBluetooth) control of Briturn/Zengge LEDnetWF lights: the
        // central, advert decoding, packet framing and name matching, shared by the
        // Mac core and the iOS app. Depends on BriturnCloud for BriturnState only.
        .library(name: "BriturnBLE", targets: ["BriturnBLE"]),
        // KEF LS50 Wireless II local HTTP control + Bonjour discovery (Foundation +
        // Network only), shared by the Mac core and the iOS app.
        .library(name: "KEFControl", targets: ["KEFControl"]),
        // Google Cast speaker control (Cast V2 via SwiftCast, Bonjour discovery,
        // radio presets, YouTube), shared by the Mac core and the iOS app.
        .library(name: "CastControl", targets: ["CastControl"]),
        // Tool-calling agent core (Foundation + FoundationModels only): transports,
        // the model-provider config and the loop. The host app supplies the tools.
        .library(name: "HomeAgent", targets: ["HomeAgent"]),
        // Tuya LAN protocol 3.4/3.5 (Foundation + CryptoKit + Network only), replacing tinytuya.
        .library(name: "TuyaLocal", targets: ["TuyaLocal"]),
        // Briturn/Zengge LAN control (UDP discovery, TCP packets, timers), replacing bridge.py.
        .library(name: "BriturnLAN", targets: ["BriturnLAN"]),
        // Native replacement for bridge.py's store, discovery and local exchange rules.
        // Depends on the protocol targets only (never MyHomeCore).
        .library(name: "NativeBackend", targets: ["NativeBackend"]),
        // Tuya IoT Core (OpenAPI, apiKey/apiSecret) client, port of tinytuya's Cloud
        // (Foundation + CryptoKit only); the fallback when the app API cannot answer.
        .library(name: "TuyaOpenAPI", targets: ["TuyaOpenAPI"]),
        // Tuya Bluetooth LE control (protocol 3): pure protocol, session over an injected
        // transport, and a CoreBluetooth transport. Foundation + CryptoKit + CommonCrypto only.
        .library(name: "TuyaBLE", targets: ["TuyaBLE"]),
        // "Keep on" selection (Foundation only): which items a switch-off may touch and which stay on.
        // Shared by Mac, iPhone and iPad; kept here so it can be unit tested.
        .library(name: "KeepOn", targets: ["KeepOn"]),
        // "My Room": picks the room the phone is in from Bluetooth signal strengths (Foundation only,
        // pure, so it can be unit tested). Shared with the iOS app.
        .library(name: "RoomFinder", targets: ["RoomFinder"]),
        // Sync of the user's stores (favorites, Keep on, room assignments, scenes) through one JSON file
        // in iCloud Drive: the merge, the engine and the shared scene layout. Shared by Mac, iPhone and
        // iPad (the Mac shares its scenes and reads Keep on). Foundation and Combine, so it can be unit tested.
        .library(name: "HomeSync", targets: ["HomeSync"]),
        // Day/Night look rule (Foundation only, pure): Day between configured local hours, Night
        // otherwise, independent of the system appearance. Shared with the iOS app.
        .library(name: "DayNight", targets: ["DayNight"]),
        // Reach model (Foundation only, pure): what a device's reachability facts mean (state, power
        // knowledge, tap outcome) and the one wording table for it. Shared by Mac, iPhone and iPad.
        .library(name: "HomeReach", targets: ["HomeReach"]),
        // Smart-plug timers (Foundation only, pure): the auto-off setting, countdown rules, and the
        // lengths a person may set. Shared by Mac, iPhone and iPad.
        .library(name: "PlugTimer", targets: ["PlugTimer"]),
        // The Scheduler page's logic (Foundation only, pure): every schedule of the home as rows, what
        // runs next, and what could not be read. Shared by Mac, iPhone and iPad.
        .library(name: "HomeSchedules", targets: ["HomeSchedules"])
    ],
    dependencies: [
        // Offline speech-to-text, the same engine stack the Pop app ships:
        // sherpa-onnx's SwiftPM product (static macOS XCFramework + the
        // `SherpaOnnx` Swift wrapper) runs Qwen3-ASR, SenseVoice and Silero VAD.
        // PINNED exact: the binary target's checksum is version-specific.
        .package(url: "https://github.com/k2-fsa/sherpa-onnx", exact: "1.13.8"),
        // Google Cast (Chromecast / Google Home Mini) sender, pure Swift on
        // Network.framework. PINNED exact; requires macOS 14.
        .package(url: "https://github.com/CreatureSurvive/SwiftCast.git", exact: "1.0.1"),
        // Qwen3-ASR on MLX (Apple-silicon GPU), optional decode backend. Community
        // Swift port, the same revision Pop pins; PINNED (a moving branch would
        // change the build under us).
        .package(url: "https://github.com/Neywa-Labs/mlx-audio-swift.git", revision: "0e03fee81e87e6d6a186fb72610589bd92fc87cd")
    ],
    targets: [
        .target(
            name: "MyHomeCore",
            dependencies: [
                "BriturnCloud",
                "BriturnBLE",
                "KEFControl",
                "CastControl",
                "HomeAgent",
                "DayNight",
                "HomeReach",
                "HomeSchedules",
                "HomeSync",
                "KeepOn",
                "PlugTimer",
                // The Swift bridge, the app's only backend (HomeBridgeFactory).
                "NativeBackend",
                .product(name: "sherpa-onnx", package: "sherpa-onnx"),
                .product(name: "SwiftCast", package: "SwiftCast"),
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
                .product(name: "MLXAudioCore", package: "mlx-audio-swift")
            ],
            path: "Sources/MyHomeCore"
        ),
        .target(
            name: "TuyaCloud",
            dependencies: ["PlugTimer"],
            path: "Sources/TuyaCloud"
        ),
        .target(
            name: "BriturnCloud",
            path: "Sources/BriturnCloud"
        ),
        .target(
            name: "BriturnBLE",
            dependencies: ["BriturnCloud"],
            path: "Sources/BriturnBLE"
        ),
        .target(
            name: "KEFControl",
            path: "Sources/KEFControl"
        ),
        .target(
            name: "CastControl",
            dependencies: [
                "KEFControl",
                .product(name: "SwiftCast", package: "SwiftCast")
            ],
            path: "Sources/CastControl"
        ),
        .target(
            name: "HomeAgent",
            path: "Sources/HomeAgent"
        ),
        .target(
            name: "TuyaLocal",
            path: "Sources/TuyaLocal"
        ),
        .target(
            name: "BriturnLAN",
            path: "Sources/BriturnLAN"
        ),
        .target(
            name: "TuyaOpenAPI",
            path: "Sources/TuyaOpenAPI"
        ),
        .target(
            name: "TuyaBLE",
            path: "Sources/TuyaBLE"
        ),
        .target(
            name: "KeepOn",
            path: "Sources/KeepOn"
        ),
        .testTarget(
            name: "KeepOnTests",
            dependencies: ["KeepOn"],
            path: "Tests/KeepOnTests"
        ),
        .target(
            name: "RoomFinder",
            path: "Sources/RoomFinder"
        ),
        .testTarget(
            name: "RoomFinderTests",
            dependencies: ["RoomFinder"],
            path: "Tests/RoomFinderTests"
        ),
        .target(
            name: "HomeSync",
            path: "Sources/HomeSync"
        ),
        .testTarget(
            name: "HomeSyncTests",
            dependencies: ["HomeSync"],
            path: "Tests/HomeSyncTests"
        ),
        .target(
            name: "DayNight",
            path: "Sources/DayNight"
        ),
        .testTarget(
            name: "DayNightTests",
            dependencies: ["DayNight"],
            path: "Tests/DayNightTests"
        ),
        .target(
            name: "HomeReach",
            path: "Sources/HomeReach",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "HomeReachTests",
            dependencies: ["HomeReach"],
            path: "Tests/HomeReachTests"
        ),
        .target(
            name: "PlugTimer",
            path: "Sources/PlugTimer"
        ),
        .target(
            name: "HomeSchedules",
            path: "Sources/HomeSchedules",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "HomeSchedulesTests",
            dependencies: ["HomeSchedules"],
            path: "Tests/HomeSchedulesTests"
        ),
        .testTarget(
            name: "PlugTimerTests",
            dependencies: ["PlugTimer"],
            path: "Tests/PlugTimerTests"
        ),
        .testTarget(
            name: "TuyaBLETests",
            dependencies: ["TuyaBLE"],
            path: "Tests/TuyaBLETests",
            // Golden vectors generated by Fixtures/gen_vectors.py (fake ids and keys only).
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "TuyaOpenAPITests",
            dependencies: ["TuyaOpenAPI"],
            path: "Tests/TuyaOpenAPITests",
            // Golden vectors generated from tinytuya's Cloud (fake credentials only).
            resources: [.copy("Fixtures")]
        ),
        .target(
            name: "NativeBackend",
            dependencies: ["TuyaLocal", "BriturnLAN", "TuyaCloud", "TuyaOpenAPI", "TuyaBLE", "HomeReach"],
            path: "Sources/NativeBackend"
        ),
        .testTarget(
            name: "NativeBackendTests",
            dependencies: ["NativeBackend", "TuyaLocal", "TuyaCloud", "BriturnLAN", "TuyaOpenAPI", "TuyaBLE"],
            path: "Tests/NativeBackendTests",
            // devices.json written by Python json.dump (fake ids and keys only).
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "BriturnCloudTests",
            dependencies: ["BriturnCloud"],
            path: "Tests/BriturnCloudTests"
        ),
        .testTarget(
            name: "TuyaLocalTests",
            dependencies: ["TuyaLocal"],
            path: "Tests/TuyaLocalTests",
            // Golden vectors generated from tinytuya (fake keys only).
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "BriturnLANTests",
            dependencies: ["BriturnLAN"],
            path: "Tests/BriturnLANTests",
            // Golden vectors generated from bridge.py (fake MACs and IPs only).
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "HomeAgentTests",
            dependencies: ["HomeAgent"],
            path: "Tests/HomeAgentTests"
        ),
        .testTarget(
            name: "TuyaCloudTests",
            dependencies: ["TuyaCloud"],
            path: "Tests/TuyaCloudTests",
            // Golden vectors generated from appapi.py (fake credentials only).
            resources: [.copy("Fixtures")]
        ),
        .executableTarget(
            name: "MyHomeApp",
            dependencies: ["MyHomeCore"],
            path: "Sources/MyHomeApp"
        ),
        .testTarget(
            name: "MyHomeCoreTests",
            dependencies: ["MyHomeCore", "BriturnCloud", "BriturnBLE", "KEFControl", "CastControl", "NativeBackend", "TuyaLocal", "HomeSync"],
            path: "Tests/MyHomeCoreTests",
            // Jev decision envelopes (shapes from Pop's fixtures, fake ids only).
            resources: [.copy("Fixtures")]
        ),
        .executableTarget(
            name: "BridgePingTest",
            dependencies: ["MyHomeCore"],
            path: "Sources/BridgePingTest"
        ),
        // Read-only KEF qualification probe: `swift run KEFProbe <ipv4>`.
        .executableTarget(
            name: "KEFProbe",
            dependencies: ["MyHomeCore"],
            path: "Sources/KEFProbe"
        ),
        // Read-only Cast qualification probe: `swift run CastProbe [seconds]`.
        .executableTarget(
            name: "CastProbe",
            dependencies: ["MyHomeCore"],
            path: "Sources/CastProbe"
        ),
        // Tuya BLE probe: `swift run TuyaBLEProbe scan 5` (status/set need a 0600 keys file).
        .executableTarget(
            name: "TuyaBLEProbe",
            dependencies: ["TuyaBLE"],
            path: "Sources/TuyaBLEProbe"
        )
    ]
)
