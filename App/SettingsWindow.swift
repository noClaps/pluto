import AppKit
import SwiftUI

/// The settings window. It shows the same values as `settings.json`.
final class SettingsWindow: NSWindow {
    static let shared = SettingsWindow()
    static let model = Model()
    let tabs = NSTabViewController()
    private init() {
        tabs.tabStyle = .toolbar
        for (title, icon, view, size) in [
            ("General", "gearshape", AnyView(General(model: Self.model)), NSSize(width: 480, height: 235)),
            (
                "Languages", "chevron.left.forwardslash.chevron.right", AnyView(Languages(model: Self.model)),
                NSSize(width: 720, height: 520)
            ),
        ] {
            let c = NSHostingController(rootView: view)
            c.sizingOptions = []
            c.title = title
            c.preferredContentSize = size
            let i = NSTabViewItem(viewController: c)
            i.label = title
            i.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
            tabs.addTabViewItem(i)
        }
        super.init(
            contentRect: .init(x: 0, y: 0, width: 480, height: 235), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        contentViewController = tabs
        toolbarStyle = .preference
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        center()
    }
    func show() {
        Toolbox.shared.prepare()
        Self.model.refresh()
        makeKeyAndOrderFront(nil)
    }
    override var title: String {
        get { tabs.tabView.selectedTabViewItem?.label ?? "Settings" }
        set {}
    }
    override func cancelOperation(_ s: Any?) { close() }

    /// Tells the views when the settings or the installed servers change.
    final class Model: ObservableObject {
        @Published var values = Settings.values
        @Published var mistake = Settings.mistake
        @Published var round = 0
        private var observers: [Any] = []
        init() {
            for n in [Settings.changed, Toolbox.changed] {
                observers.append(
                    NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                        self?.refresh()
                    })
            }
        }
        func refresh() {
            values = Settings.values
            mistake = Settings.mistake
            round += 1
        }
        func bind<T>(_ p: WritableKeyPath<Settings.Values, T>) -> Binding<T> {
            .init {
                self.values[keyPath: p]
            } set: { v in
                Settings.change { $0[keyPath: p] = v }
            }
        }
        func language<T>(_ id: String, _ p: WritableKeyPath<Settings.ForLanguage, T>) -> Binding<T> {
            .init {
                self.values.languages[id, default: .init()][keyPath: p]
            } set: { v in
                Settings.change { $0.languages[id, default: .init()][keyPath: p] = v }
            }
        }
        func server<T>(_ id: String, _ p: WritableKeyPath<Settings.ForServer, T>) -> Binding<T> {
            .init {
                self.values.servers[id, default: .init()][keyPath: p]
            } set: { v in
                Settings.change { $0.servers[id, default: .init()][keyPath: p] = v }
            }
        }
    }
}

private struct MistakeRow: View {
    let text: String
    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 2) {
                    Text("settings.json has a mistake")
                    Text(text + " The last working settings are in use.").font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Open File") { AppDelegate.shared.open([Settings.url]) }
            }
        }
    }
}

/// Drawn by AppKit, so that it follows light and dark.
private struct Icon: NSViewRepresentable {
    let name: String
    func makeNSView(context: Context) -> NSImageView { NSImageView(image: FileIcon.image(name, side: 16)) }
    func updateNSView(_ v: NSImageView, context: Context) {}
}

private struct General: View {
    @ObservedObject var model: SettingsWindow.Model
    var body: some View {
        Form {
            if let m = model.mistake { MistakeRow(text: m) }
            Section {
                Picker("Theme", selection: model.bind(\.theme)) {
                    Text("System").tag(Settings.Appearance.system)
                    Text("Light").tag(Settings.Appearance.light)
                    Text("Dark").tag(Settings.Appearance.dark)
                }
                LabeledContent("Font size") {
                    HStack(spacing: 6) {
                        Text("\(Int(model.values.fontSize)) pt").monospacedDigit().foregroundStyle(.secondary)
                        Stepper("Font size", value: model.bind(\.fontSize), in: 8...40).labelsHidden()
                    }
                }
                Toggle("Inlay hints", isOn: model.bind(\.inlayHints))
                Toggle(isOn: model.bind(\.updateGrammars)) {
                    Text("Look for highlighting updates")
                    Text("Once a day. Pluto asks before it updates a language.").font(.callout).foregroundStyle(
                        .secondary)
                }
            }.disabled(model.mistake != nil)
        }.formStyle(.grouped)
    }
}

private struct Languages: View {
    @ObservedObject var model: SettingsWindow.Model
    @SwiftUI.State private var chosen: String? = "rust"
    private let all = Language.all.filter { !$0.name.isEmpty }.sorted {
        $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
    var body: some View {
        HStack(spacing: 0) {
            List(all, id: \.id, selection: $chosen) { l in
                Label {
                    Text(l.name)
                } icon: {
                    Icon(name: l.extensions.first.map { "x." + $0 } ?? l.filenames.first ?? "").frame(width: 16, height: 16)
                }.listRowSeparator(.hidden)
            }.frame(width: 190)
            Divider()
            if let l = all.first(where: { $0.id == chosen }) {
                details(l).id(l.id)
            } else {
                Text("Choose a language").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
    private func details(_ l: Language) -> some View {
        Form {
            if let m = model.mistake { MistakeRow(text: m) }
            Group {
                Section {
                    Draft(
                        "Extensions", prompt: l.extensions.joined(separator: ", "),
                        value: model.language(l.id, \.extensions).wrappedValue?.joined(separator: ", ")
                            ?? l.extensions.joined(separator: ", ")
                    ) { s in
                        let e = Settings.clean(s.components(separatedBy: .init(charactersIn: ", ")))
                        model.language(l.id, \.extensions).wrappedValue = e.isEmpty || e == l.extensions ? nil : e
                    }
                    Toggle("Format on save", isOn: model.language(l.id, \.formatOnSave))
                    LabeledContent("Highlighting") {
                        let g = Grammars.state(l.id)
                        HStack(spacing: 8) {
                            Text(g.text).textSelection(.enabled)
                            if let b = g.button { Button(b, action: g.action).controlSize(.small) }
                        }
                    }
                }
                ForEach(l.servers.compactMap { ServerKind.named($0.name) }, id: \.id) {
                    ServerSection(model: model, kind: $0)
                }
            }.disabled(model.mistake != nil)
        }.formStyle(.grouped)
    }
}

/// A text field that applies when the user is done with it.
private struct Draft: View {
    let title: String, prompt: String, value: String, apply: (String) -> Void
    @SwiftUI.State private var text: String
    @FocusState private var focused: Bool
    init(_ t: String, prompt p: String, value v: String, apply a: @escaping (String) -> Void) {
        title = t
        prompt = p
        value = v
        apply = a
        _text = SwiftUI.State(initialValue: v)
    }
    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt)).focused($focused).onSubmit { apply(text) }
            .onChange(of: focused) { if !focused { apply(text) } }.onChange(of: value) { text = value }.onDisappear {
                if text != value { apply(text) }
            }
    }
}

private struct ServerSection: View {
    @ObservedObject var model: SettingsWindow.Model
    let kind: ServerKind
    @SwiftUI.State private var options = ""
    @SwiftUI.State private var wrong: String?
    @FocusState private var typing: Bool
    private var mine: Settings.ForServer { model.values.servers[kind.id] ?? .init() }
    private func state(_ kind: ServerKind) -> (text: String, install: Bool) {
        let box = Toolbox.shared
        if let p = box.installing[kind.id] { return ("Installing… \(Int(p * 100))%", false) }
        if let f = box.failures[kind.id] { return ("Installing failed: \(f)", true) }
        switch box.availability(kind) {
        case .checking: return ("Checking its version…", false)
        case .command(let c):
            let ours = c.contains { $0.hasPrefix(Toolbox.folder.path) }
            return (ours ? "Installed by Pluto" : (c[0] as NSString).abbreviatingWithTildeInPath, false)
        case .missing: return (box.path == nil ? "Looking…" : "Not installed", box.path != nil && kind.source != nil)
        case .needs(let s): return (s, false)
        }
    }
    var body: some View {
        Section {
            Toggle(isOn: model.server(kind.id, \.enabled)) {
                Text(kind.id)
                status(kind)
            }
            if mine.enabled {
                HStack {
                    Draft("Path", prompt: "Automatic", value: mine.path ?? "") { s in
                        let s = s.trimmingCharacters(in: .whitespaces)
                        model.server(kind.id, \.path).wrappedValue = s.isEmpty ? nil : s
                    }
                    Button("Choose…", action: choose)
                }
                LabeledContent("Options") {
                    VStack(alignment: .leading, spacing: 4) {
                        TextEditor(text: $options).font(.system(size: 11, design: .monospaced)).focused($typing)
                            .multilineTextAlignment(.leading).frame(height: options.contains("\n") ? 96 : 34)
                            .scrollContentBackground(.hidden).padding(4).background(
                                .quinary, in: .rect(cornerRadius: 6)
                            ).accessibilityLabel("Options")
                        if let wrong { Text(wrong).font(.callout).foregroundStyle(.red) }
                    }.frame(width: 300)
                }
                ForEach(kind.helpers, id: \.id) { h in
                    LabeledContent {
                    } label: {
                        Text(h.id)
                        status(h)
                    }
                }
            }
        }
        .onAppear { options = mine.options ?? "{}" }.onChange(of: mine.options) {
            options = mine.options ?? "{}"
            wrong = nil
        }.onChange(of: typing) { if !typing { apply() } }.onDisappear { if options != mine.options ?? "{}" { apply() } }
    }
    private func apply() {
        let t = options.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty {
            options = "{}"
            wrong = nil
            model.server(kind.id, \.options).wrappedValue = nil
            return
        }
        guard let o = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any] else {
            wrong = "Not saved: this must be a JSON object."
            return
        }
        wrong = nil
        model.server(kind.id, \.options).wrappedValue = o.isEmpty ? nil : Settings.pretty(o)
    }
    private func status(_ k: ServerKind) -> some View {
        let state = state(k)
        return HStack(spacing: 8) {
            Text(state.text).font(.callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            if state.install, mine.enabled { Button("Install") { accept(k) }.controlSize(.small) }
        }
    }
    private func accept(_ kind: ServerKind) {
        PlutoApp.State.shared.accept(kind.id)
        Toolbox.shared.prepare()
        Toolbox.shared.install([kind])
    }
    private func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.showsHiddenFiles = true
        if p.runModal() == .OK, let u = p.url {
            model.server(kind.id, \.path).wrappedValue = (u.path as NSString).abbreviatingWithTildeInPath
        }
    }
}
