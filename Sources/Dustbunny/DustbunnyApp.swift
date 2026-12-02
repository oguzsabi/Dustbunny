import SwiftUI
import AppKit
import DustbunnyCore

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-icon"), i + 1 < args.count {
            MainActor.assumeIsolated { renderIcon(to: URL(fileURLWithPath: args[i + 1])) }
            return
        }
        DustbunnyApp.main()
    }

    @MainActor
    static func renderIcon(to url: URL) {
        let r = ImageRenderer(content: AppIconArt())
        r.scale = 1
        guard let cg = r.cgImage else { fputs("render failed\n", stderr); exit(1) }
        let rep = NSBitmapImageRep(cgImage: cg)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

struct DustbunnyApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("Dustbunny") {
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
        }

        Settings {
            SettingsView().environment(model)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 235, ideal: 250)
        } detail: {
            ZStack {
                Backdrop()
                detail
            }
            .safeAreaInset(edge: .bottom) {
                if case .area = model.screen, !model.allFindings.isEmpty { CleanBar() }
            }
        }
        .sheet(isPresented: $model.showConfirm, onDismiss: { model.showResult = false }) {
            CleanFlowSheet().environment(model)
        }
        .overlay(alignment: .top) {
            if let n = model.notice {
                Toast(text: n) { model.notice = nil }
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring, value: model.notice)
    }

    @ViewBuilder
    private var detail: some View {
        switch model.screen {
        case .home: HomeView()
        case .area(let a): AreaView(area: a)
        case .tips: TipsView()
        case .history: HistoryView()
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: Binding(get: { model.screen }, set: { if let s = $0 { model.screen = s } })) {
            HStack(spacing: 10) {
                DustBunny(mood: .calm, size: 30, animated: false)
                Text("Dustbunny").font(.rounded(17, .heavy)).foregroundStyle(Theme.ink)
            }
            .padding(.vertical, 6)
            .selectionDisabled()

            row(.home, "Smart Scan", "sparkle.magnifyingglass", Theme.pink, size: nil)

            Section("Clean up") {
                ForEach(Area.allCases) { area in
                    row(.area(area), area.title, Theme.symbol(area), Theme.color(area),
                        size: model.foundBytes(in: area) > 0 ? model.foundBytes(in: area) : nil)
                }
            }
            Section("More") {
                row(.tips, "Tips", "lightbulb.fill", Theme.butter, size: nil)
                row(.history, "History", "clock.arrow.circlepath", Theme.mint, size: nil)
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ screen: Screen, _ title: String, _ symbol: String, _ color: Color, size: Int64?) -> some View {
        HStack(spacing: 10) {
            IconBlob(symbol: symbol, color: color, size: 24)
            Text(title).font(.rounded(13, .semibold)).lineLimit(1).layoutPriority(1)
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
        .task {
            try? await Task.sleep(for: .seconds(6))
            close()
        }
    }
}
