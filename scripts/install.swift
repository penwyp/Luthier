import AppKit

let files = FileManager.default
let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let bundleID = "com.penwyp.luthier"

func install() throws {
    let replacing = files.fileExists(atPath: destination.path)
    if replacing && Bundle(url: destination)?.bundleIdentifier != bundleID {
        throw NSError(domain: "Luthier", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "目标不是 Luthier，已停止替换 \(destination.path)"
        ])
    }

    // Stage on the same volume so a failed copy or swap leaves the old app intact.
    let stage = destination.deletingLastPathComponent().appendingPathComponent(".luthier-\(UUID())")
    try files.createDirectory(at: stage, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: stage) }
    let app = stage.appendingPathComponent("Luthier.app")
    try files.copyItem(at: URL(fileURLWithPath: "dist/Luthier.app"), to: app)

    let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    for process in running { process.terminate() }
    let deadline = Date().addingTimeInterval(15)
    while running.contains(where: { !$0.isTerminated }) {
        guard Date() < deadline else {
            throw NSError(domain: "Luthier", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Luthier 尚未退出，请用 ⌘Q 退出后重试。"
            ])
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    let flags = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
    guard renamex_np(app.path, destination.path, flags) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    // tccutil needs the bundle ID registered even before the first launch.
    let status = LSRegisterURL(destination as CFURL, true)
    guard status == noErr else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: "应用已复制，但注册 \(destination.path) 失败（OSStatus \(status)）"
        ])
    }
    print("已安装 \(destination.path)")
}

do {
    try install()
} catch {
    FileHandle.standardError.write(Data("安装失败：\(error.localizedDescription)\n".utf8))
    exit(1)
}
