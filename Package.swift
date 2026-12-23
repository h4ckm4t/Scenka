// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Scenka",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Scenka", targets: ["Scenka"]),
    ],
    targets: [
        // Model scen, biblioteka i konfiguracja: bez AppKit, do współdzielenia
        // z przyszłym rozszerzeniem ekranu blokady.
        .target(
            name: "ScenkaCore",
            path: "Sources/ScenkaCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Aplikacja: silnik tapet, renderery, pasek menu.
        .executableTarget(
            name: "Scenka",
            dependencies: ["ScenkaCore"],
            path: "Sources/Scenka",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
