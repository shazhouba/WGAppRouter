import Foundation
import Darwin
import WGAppRouterCore

// 忽略 SIGPIPE，避免客户端提前断开导致守护进程退出
signal(SIGPIPE, SIG_IGN)
signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)

let processManager = SingBoxProcessManager()
let daemonServer = DaemonServer(socketPath: AppPaths.socketPath, manager: processManager)

do {
    try daemonServer.start()
    fputs("[wg-router-daemon] 已启动并监听 \(AppPaths.socketPath) (uid=\(getuid()))\n", stderr)
} catch {
    fputs("[wg-router-daemon] 启动失败：\(error.localizedDescription)\n", stderr)
    exit(1)
}

func setupSignalSource(_ sig: Int32) -> DispatchSourceSignal {
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .global(qos: .userInitiated))
    source.setEventHandler {
        fputs("[wg-router-daemon] 接收到退出信号 \(sig)，开始清理…\n", stderr)
        daemonServer.stop()
        processManager.shutdownCleanly()
        exit(0)
    }
    source.resume()
    return source
}

let sigIntSource = setupSignalSource(SIGINT)
let sigTermSource = setupSignalSource(SIGTERM)

// 保持强引用并进入主事件循环
withExtendedLifetime((sigIntSource, sigTermSource, daemonServer, processManager)) {
    dispatchMain()
}
