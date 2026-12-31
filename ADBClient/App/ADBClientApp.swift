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
        }
    }
}

/// Hosts the main tab UI and plays the animated launch screen on top of it.
struct RootView: View {
    @State private var showSplash = true

    var body: some View {
        ZStack {
            ContentView()
            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 2_100_000_000)
            withAnimation(.easeOut(duration: 0.55)) {
                showSplash = false
            }
        }
    }
}

struct ContentView: View {
    var body: some View {
        TabView {
            DeviceView()
                .tabItem { Label("Device", systemImage: "antenna.radiowaves.left.and.right") }
            AppsView()
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
            FilesView()
                .tabItem { Label("Files", systemImage: "folder") }
            TerminalView()
                .tabItem { Label("Terminal", systemImage: "terminal") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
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
