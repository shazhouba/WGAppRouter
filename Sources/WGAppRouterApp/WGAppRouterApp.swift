import SwiftUI
import AppKit
import WGAppRouterCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 允许常规窗口在 Dock 出现，同时常驻菜单栏
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 关闭主窗口后继续常驻菜单栏
        false
    }
}

@main
struct WGAppRouterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var viewModel = AppViewModel()

    var body: some Scene {
        Window("WGAppRouter", id: "main") {
            MainWindowView(viewModel: viewModel)
                .frame(minWidth: 900, minHeight: 620)
        }
        .windowStyle(.automatic)
        .defaultSize(width: 1020, height: 680)

        MenuBarExtra {
            MenuBarPopoverView(viewModel: viewModel)
        } label: {
            Label {
                Text("WGAppRouter")
            } icon: {
                Image(systemName: menuBarIconName)
            }
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarIconName: String {
        if !viewModel.daemonConnected {
            return "shield.slash"
        }
        return viewModel.isEngineRunning
            ? "network.badge.shield.half.filled"
            : "shield"
    }
}
