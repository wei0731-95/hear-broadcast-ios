// swift-tools-version:5.10
// HearKit：聽見廣播的接收端核心（數據機、協定 v3、防偽、模板庫、收件匣）。
// 純 Swift＋Accelerate，不依賴 UIKit，可以用 `swift test -c release` 在 Mac 上跑全部模擬測試。
import PackageDescription

let package = Package(
    name: "HearKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HearKit", targets: ["HearKit"]),
    ],
    targets: [
        .target(name: "HearKit"),
        .testTarget(
            name: "HearKitTests",
            dependencies: ["HearKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
