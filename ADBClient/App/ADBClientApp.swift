import SwiftUI

@main
struct ADBClientApp: App {
    @StateObject private var manager: DeviceManager
    @StateObject private var terminal: TerminalModel

    init() {
        let manager = DeviceManager()
        _manager = StateObject(wrappedValue: manager)
        _terminal = StateObject(wrappedValue: TerminalModel(manager: manager))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(manager)
                .environmentObject(terminal)
                .tint(Color(red: 0.86, green: 0.08, blue: 0.19))
        }
    }
}

/// Hosts the main tab UI and plays the animated launch screen on top of it.
struct RootView: View {
    @EnvironmentObject private var manager: DeviceManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSplash = true

    var body: some View {
        ZStack {
            ContentView()
            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(1)
                    .onTapGesture { dismissSplash() }
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            dismissSplash()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { await manager.reconnectLast() }
            }
        }
    }
}

extension RootView {
    fileprivate func dismissSplash() {
        withAnimation(.easeOut(duration: 0.4)) { showSplash = false }
    }
}

struct ContentView: View {
    var body: some View {
        TabView {
            DeviceView()
                .tabItem { Label("Device", systemImage: "antenna.radiowaves.left.and.right") }
            AppsView()
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
            InstallView()
                .tabItem { Label("Install", systemImage: "arrow.down.app") }
            TerminalView()
                .tabItem { Label("Terminal", systemImage: "terminal") }
            ToolboxView()
                .tabItem { Label("Toolbox", systemImage: "wrench.and.screwdriver") }
        }
        .liquidGlassTabBar()
    }
}

private extension View {
    /// On iOS 26 the system TabView already renders as Liquid Glass; this also lets it shrink while scrolling.
    @ViewBuilder
    func liquidGlassTabBar() -> some View {
        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
    }
}
