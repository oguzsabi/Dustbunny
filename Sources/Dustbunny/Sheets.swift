import SwiftUI
import DustbunnyCore

/// One sheet for the whole clean-up: confirm, then sweeping, then the result.
/// (Chaining separate sheets loses the later ones while the first is still closing.)
struct CleanFlowSheet: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Group {
            if model.cleaning { CleaningSheet() }
            else if model.showResult { ResultSheet() }
            else { ConfirmSheet() }
        }
        .interactiveDismissDisabled(model.cleaning)
        .overlay(alignment: .top) {
            if model.noticeIsInSheet, let n = model.notice {
                Toast(text: n) { model.notice = nil }.padding(14)
            }
        }
    }
}

struct ConfirmSheet: View {
    /// Apps first: one that another program asked for (`FinderService`) must not be below the fold under a scan's finds.
    static let order: [Area] = [.uninstall, .apps] + Area.allCases.filter { ![.uninstall, .apps].contains($0) }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let picked = model.confirmPicks
        let review = picked.filter { $0.safety == .review }
        let openApps = model.openApps(for: picked)
        let locked = openApps.isEmpty ? 0 : picked.filter { model.blockedBy($0) != nil }.count
        VStack(spacing: 16) {
            DustBunny(mood: .calm, size: 80)
            Text("Move \(Wording.items(picked)) to the Trash?")
                .font(.rounded(22, .bold)).foregroundStyle(Theme.ink)
            Text("\(Bytes.format(Cleaner.totalBytes(picked))) in total")
                .font(.rounded(14)).foregroundStyle(Theme.muted)

            SheetScroll(maxHeight: 220) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(ConfirmSheet.order) { area in
                        let list = picked.filter { $0.area == area }
                        if !list.isEmpty {
                            HStack {
                                IconBlob(symbol: Theme.symbol(area), color: Theme.color(area), size: 22)
                                Text(area.title).font(.rounded(13, .bold))
                                Spacer()
                                Text(Bytes.format(list.reduce(0) { $0 + $1.bytes })).font(.rounded(13, .bold)).monospacedDigit()
                            }
                            ForEach(list) { f in
                                HStack {
                                    Text(Wording.confirmTitle(f)).lineLimit(1).truncationMode(.middle)
                                    if f.safety == .review { SafetyPill(safety: .review) }
                                    Spacer()
                                    Text(Bytes.format(f.bytes)).monospacedDigit()
                                }
                                .font(.rounded(12)).foregroundStyle(Theme.muted)
                                .padding(.leading, 30)
                                // Why an app's file needs a look: it may hold documents, or be another app's.
                                if f.area == .uninstall, let note = f.note {
                                    Text(note).font(.rounded(11)).foregroundStyle(Theme.peach)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.leading, 30)
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
            .background(Theme.wash.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))

            if !openApps.isEmpty {
                OpenAppBox(apps: openApps, text: locked == picked.count ? "Nothing here can move until \(openApps.count == 1 ? "it's" : "they're") closed."
                    : "\(locked) of these will stay until \(openApps.count == 1 ? "it's" : "they're") closed.")
            }

            if !model.confirmData.isEmpty { AppDataBox() }

            Callout(symbol: "arrow.uturn.backward.circle.fill", color: Theme.mint,
                    text: Wording.trashPromise)
            if !review.isEmpty {
                Callout(symbol: "exclamationmark.circle.fill", color: Theme.peach,
                        text: "\(review.reduce(0) { $0 + $1.count }.formatted()) of these are marked “Check first”. Make sure you don't need them.")
            }

            HStack {
                Button("Not now") { dismiss() }
                    .buttonStyle(SoftButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    Task { await model.clean() }
                } label: {
                    Label("Move to Trash", systemImage: "trash")
                }
                .buttonStyle(BubbleButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty || locked == picked.count)
            }
        }
        .padding(26)
        .frame(width: 480)
        .background(Theme.card)
    }
}

/// An app in the way, in the confirm and the result, with the button to quit it.
struct OpenAppBox: View {
    let apps: [RunningApp]
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            OpenAppNote(apps: apps)
            Text(text).font(.rounded(12)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.peach.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Asks whether the data of the apps being uninstalled goes too. Off until ticked.
struct AppDataBox: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let data = model.confirmData
        Toggle(isOn: $model.movesAppData) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Wording.alsoMoveData(of: model.confirmApps.map(\.title)))
                    .font(.rounded(14, .semibold)).foregroundStyle(Theme.ink)
                Text(Wording.appData(data)).font(.rounded(12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.sky.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// A scrolling box in a sheet: as tall as what's in it, up to `maxHeight`, then it scrolls. A plain `ScrollView`
/// with only a `maxHeight` may be any smaller height, and a sheet that changes size squeezes it to nothing.
struct SheetScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView { content }
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct Callout: View {
    let symbol: String
    let color: Color
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).font(.system(size: 16))
            Text(text).font(.rounded(13)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct CleaningSheet: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 16) {
            DustBunny(mood: .busy, size: 110)
            Text("Sweeping…").font(.rounded(20, .bold)).foregroundStyle(Theme.ink)
            ProgressView(value: model.cleanProgress).tint(Theme.pink).frame(width: 260)
        }
        .padding(34)
        .frame(width: 380)
        .background(Theme.card)
        .interactiveDismissDisabled()
    }
}

struct ResultSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmEmpty = false

    var body: some View {
        let s = model.lastSession
        VStack(spacing: 14) {
            DustBunny(mood: (s?.records.isEmpty ?? true) ? .sleepy : .happy, size: 110)
            if let s, !s.records.isEmpty {
                Text("Moved \(Bytes.format(s.bytes)) to the Trash")
                    .font(.rounded(22, .bold)).foregroundStyle(Theme.ink)
                Text(Wording.spaceBack)
                    .font(.rounded(14)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Nothing was moved").font(.rounded(22, .bold)).foregroundStyle(Theme.ink)
            }

            if let s, !s.failures.isEmpty {
                DisclosureGroup("\(s.failures.count) item\(s.failures.count == 1 ? "" : "s") stayed put") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(s.failures.prefix(Wording.longList), id: \.self) { f in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(f.title).font(.rounded(12, .semibold))
                                Text(f.reason).font(.rounded(12)).foregroundStyle(Theme.muted)
                            }
                        }
                        if let more = Wording.more(s.failures.count) { Text(more).font(.rounded(12)).foregroundStyle(Theme.muted) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
                .font(.rounded(13, .semibold))
                .padding(12)
                .background(Theme.peach.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }

            let retry = model.retryable
            if !retry.isEmpty {
                let openApps = model.openApps(for: retry)
                if openApps.isEmpty {
                    Button { model.retryStayed() } label: {
                        Label("Try the \(retry.count == 1 ? "one" : "\(retry.count)") that stayed again", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SoftButtonStyle(tint: Theme.peach))
                } else {
                    OpenAppBox(apps: openApps, text: "Once \(openApps.count == 1 ? "it's" : "they're") closed you can try what stayed again.")
                }
            }

            HStack {
                if let s, !s.records.isEmpty {
                    Button {
                        Task { await model.restore(s) }
                        dismiss()
                    } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(model.restoring)
                    Button { confirmEmpty = true } label: { Label("Empty Trash…", systemImage: "trash.slash") }
                        .buttonStyle(SoftButtonStyle(tint: Theme.pink))
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(BubbleButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        .frame(width: 460)
        .background(Theme.card)
        .emptyTrashAlert(isPresented: $confirmEmpty) {
            Task { await model.emptyTrash() }
            dismiss()
        }
    }
}

/// Promises the app makes in words, kept in one place so tests can hold them to what the app does.
enum Wording {
    static let trashPromise = "Nothing gets deleted. It all goes to the Trash, and you can put it back from History until the Trash is emptied (Finder or iCloud may empty it after 30 days)."
    static let spaceBack = "Your Mac gets the space back when you empty the Trash. Time Machine's local snapshots can hold some of it for a day or so after that."
    /// An app's files often share one name, its bundle ID; the folder tells a cache from a container with documents.
    static func confirmTitle(_ f: Finding) -> String {
        if !f.files.isEmpty { return "\(f.title): \(f.files.count.formatted()) files" }
        guard [ManualRule.uninstall, ManualRule.removedApp].contains(f.ruleID), f.url.pathExtension.lowercased() != "app" else { return f.title }
        return "\(f.url.deletingLastPathComponent().lastPathComponent): \(f.title)"
    }
    /// "3 items", with every file of a find that stands for many.
    static func items(_ list: [Finding]) -> String {
        let n = list.reduce(0) { $0 + $1.count }
        return "\(n.formatted()) item\(n == 1 ? "" : "s")"
    }
    /// Long lists show this many rows and then say how many more there are: thousands of rows would freeze the window.
    static let longList = 200
    static func more(_ total: Int) -> String? {
        total > longList ? "and \((total - longList).formatted()) more" : nil
    }
    /// Every file, for a dialog with no list of its own.
    static func fileList(_ data: [Finding]) -> String {
        data.map { f in f.detail + (f.note.map { " (\($0))" } ?? "") }.joined(separator: "\n")
    }
    static func alsoMoveData(of apps: [String]) -> String {
        apps.count == 1 ? "Also move \(apps[0])'s data to the Trash" : "Also move these \(apps.count) apps' data to the Trash"
    }
    /// What the box takes, with a word of care when some of it may be the person's own work.
    static func appData(_ data: [Finding]) -> String {
        let size = data.reduce(0) { $0 + $1.bytes }
        let count = "\(data.count) item\(data.count == 1 ? "" : "s")\(size > 0 ? ", \(Bytes.format(size))" : "") in your Library."
        let care = data.contains { AppModel.isContainer($0.url) } ? " Can include documents you made in the app." : ""
        return count + care + " If you leave it, you can still remove it later from Leftovers."
    }
    static let trashIsEmpty = "The Trash is already empty."
    static let emptyTrashWarning = "This deletes everything in the Trash forever, including things you put there yourself, items in the Trash on other drives, and iCloud Drive items you deleted on this Mac. Nothing can be put back afterwards."
}

extension View {
    /// Turns an Empty Trash button off when there's nothing to empty, and says so on hover. The tooltip is added
    /// outside `disabled`, so it belongs to a view that's still on.
    func offWhenTrashIsEmpty(_ trash: TrashContents) -> some View {
        disabled(trash == .empty).help(trash == .empty ? Wording.trashIsEmpty : "")
    }

    func emptyTrashAlert(isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        alert("Empty the Trash for good?", isPresented: isPresented) {
            Button("Cancel", role: .cancel) {}
            Button("Empty Trash", role: .destructive, action: perform)
        } message: {
            Text(Wording.emptyTrashWarning)
        }
    }
}
