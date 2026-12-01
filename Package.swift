// swift-tools-version: 6.0
// ↑ 第一行注释不是普通注释：它声明这个包需要 Swift 6.0 及以上的工具来构建。

import PackageDescription

let package = Package(
    name: "AgySwitch",
    // 最低支持的系统版本。macOS 14 起才有后面界面要用的 @Observable。
    platforms: [.macOS(.v14)],
    // products：这个包"对外提供"什么。
    products: [
        // 一个库：核心逻辑，以后菜单栏 App 和命令行都会用它。
        .library(name: "AgyCore", targets: ["AgyCore"]),
        // 一个可执行程序：给 agent 和终端用的命令行工具。
        .executable(name: "agyq", targets: ["agyq"]),
    ],
    // targets：真正的代码单元，每个对应 Sources/ 或 Tests/ 下的一个文件夹。
    targets: [
        .target(name: "AgyCore"),
        .executableTarget(name: "agyq", dependencies: ["AgyCore"]),
        .testTarget(
            name: "AgyCoreTests",
            dependencies: ["AgyCore"],
            // 把 Fixtures 文件夹原样复制进测试包，测试里用 Bundle.module 读取
            resources: [.copy("Fixtures")]
        ),
    ]
)
