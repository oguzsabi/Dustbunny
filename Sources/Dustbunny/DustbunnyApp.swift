import SwiftUI
import AppKit
import DustbunnyCore

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if CLI.wants(args) { exit(CLI.run(args)) }
        if let i = args.firstIndex(of: "--render-icon"), i + 1 < args.count {
            MainActor.assumeIsolated { renderIcon(to: URL(fileURLWithPath: args[i + 1])) }
            return
        }
        if let i = args.firstIndex(of: "--render-dmg-background"), i + 1 < args.count {
            let scale = i + 2 < args.count ? Double(args[i + 2]) ?? 1 : 1
            MainActor.assumeIsolated { renderDMGBackground(to: URL(fileURLWithPath: args[i + 1]), scale: scale) }
            return
        }
        MenuBarMetric.migrate()
        DustbunnyApp.main()
    }

    /// The picture behind the icons in the disk image window (660×400 points).
    @MainActor
    static func renderDMGBackground(to url: URL, scale: Double) {
        render(DMGBackground(), scale: scale, to: url)
    }

    @MainActor
    static func renderIcon(to url: URL) {
        render(AppIconArt(), scale: 1, to: url)
    }

    /// Draws `view` in light mode and writes it as a new PNG.
    @MainActor
    private static func render(_ view: some View, scale: Double, to url: URL) {
        let r = ImageRenderer(content: view.environment(\.colorScheme, .light))
        r.scale = scale
        guard let cg = r.cgImage else { fputs("render failed\n", stderr); exit(1) }
        writeNew(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]), to: url)
    }

    /// The build scripts call these flags on the shipped app, so anyone could too. Only ever create a new file:
    /// never overwrite one or follow a symlink with the app's folder access.
    static func writeNew(_ data: Data?, to url: URL) {
        guard let data else { fputs("render failed\n", stderr); exit(1) }
        do { try data.write(to: url, options: .withoutOverwriting) } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }
}

struct DustbunnyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("Dustbunny", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 940, minHeight: 680)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Clean") {
                Button("Scan") { Task { await model.scan() } }.keyboardShortcut("r")
            }
            MainWindowCommands()
        }

        Settings {
            SettingsView().environment(model)
        }

        MonitorScenes()
    }
}

/// Clicking the Dock icon brings the main window back, even while a monitor window is open
/// (SwiftUI only reopens it when no window at all is on screen).
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var asLoginItem = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { asLoginItem = AppPresence.launchedAsLoginItem }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The launch event can be read at either point; asked at both.
        MainActor.assumeIsolated {
            AppPresence.finishLaunching(asLoginItem: asLoginItem || AppPresence.launchedAsLoginItem)
            UsageHistoryModel.shared.update()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { UsageHistoryModel.shared.saveOnQuit() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            let mainShown = NSApp.windows.contains { MonitorWindows.isMainWindow($0, includeClosed: false) }
            guard !mainShown, let open = MonitorWindows.opener else { return true }
            MonitorWindows.openMain(open)
            return false
        }
    }
}

/// Window > Dustbunny (⌘0), so the main window can always be found again.
struct MainWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(before: .windowList) {
            Button("Dustbunny") { MonitorWindows.openMain(openWindow) }
                .keyboardShortcut("0")
            Divider()
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 235, ideal: 250)
        } detail: {
            ZStack {
                Backdrop()
                VStack(spacing: 0) {
                    if !model.hasFullDiskAccess && model.screen.benefitsFromFullDiskAccess && !model.fdaBannerDismissed {
                        FullDiskAccessBanner()
                    }
                    // minHeight 0: a tall screen scrolls inside its own lists instead of pushing the window content up.
                    detail.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
                }
            }
            .safeAreaInset(edge: .bottom) {
                if model.screen.showsCleanBar, !model.selectedFindings.isEmpty || { if case .area = model.screen { true } else { false } }() { CleanBar() }
            }
        }
        .sheet(isPresented: $model.showConfirm, onDismiss: { model.showResult = false }) {
            CleanFlowSheet().environment(model)
        }
        .sheet(isPresented: $model.showFullDiskAccessHelp) { FullDiskAccessSheet().environment(model) }
        .sheet(isPresented: $model.showPrivacy) { PrivacySheet().environment(model) }
        .sheet(isPresented: $model.showWelcome) { WelcomeSheet().environment(model) }
        .overlay(alignment: .top) {
            if let n = model.notice {
                Toast(text: n) { model.notice = nil }
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring, value: model.notice)
        .onAppear { MonitorWindows.opener = openWindow }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccess()
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.screen {
        case .home: HomeView()
        case .area(let a): AreaView(area: a)
        case .tips: TipsView()
        case .history: HistoryView()
        case .spaceMap: SpaceMapView()
        case .trash: TrashView()
        case .uninstaller: UninstallerView()
        case .duplicates, .similarImages: CopiesView(screen: model.screen).id(model.screen)
        case .loginItems: LoginItemsView()
        case .privacy: AreaView(area: .privacy)
        case .permissions: PermissionsView()
        case .screenClean: ScreenCleanView()
        case .maintenance: MaintenanceView()
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: Binding(get: { model.screen }, set: { if let s = $0 { model.screen = s } })) {
            HStack(spacing: 10) {
                DustBunny(mood: .calm, size: 30, animated: false)
                Text("Dustbunny").font(.rounded(17, .heavy)).foregroundStyle(Theme.ink)
            }
            .padding(.vertical, 6)
            .selectionDisabled()

            row(.home)
            ForEach(SidebarSection.all) { section in
                Section(section.title) {
                    ForEach(section.screens, id: \.self) { row($0) }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                if !model.hasFullDiskAccess {
                    Button { model.showFullDiskAccessHelp = true } label: {
                        Label("Full Disk Access is off", systemImage: "lock.fill")
                            .font(.rounded(12, .semibold)).foregroundStyle(Theme.peach)
                    }
                    .buttonStyle(.plain)
                }
                Button { model.showPrivacy = true } label: {
                    Label("Private by design", systemImage: "hand.raised.fill")
                        .font(.rounded(12, .semibold)).foregroundStyle(Theme.mint)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
    }

    private func row(_ screen: Screen) -> some View {
        let size: Int64? = {
            if case .area(let a) = screen, model.foundBytes(in: a) > 0 { return model.foundBytes(in: a) }
            return nil
        }()
        return HStack(spacing: 10) {
            IconBlob(symbol: screen.symbol, color: screen.color, size: 24)
            Text(screen.title).font(.rounded(13, .semibold)).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 4)
            if let size {
                Text(Bytes.format(size)).font(.rounded(10, .semibold)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .tag(screen)
    }
}

struct Toast: View {
    let text: String
    let close: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill").foregroundStyle(Theme.lavender)
            Text(text).font(.rounded(13, .medium)).foregroundStyle(Theme.ink)
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.cardLine))
        .shadow(color: .black.opacity(0.1), radius: 12, y: 4)
        .task(id: text) {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            close()
        }
    }
}
