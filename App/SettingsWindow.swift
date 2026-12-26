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
            ("Snippets", "text.badge.plus", AnyView(Snippets(model: Self.model)), NSSize(width: 720, height: 520)),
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

private struct Snippets: View {
    @ObservedObject var model: SettingsWindow.Model
    @SwiftUI.State private var chosen: String?
    @SwiftUI.State private var search = ""
    private struct Item: Identifiable {
        let id: String, trigger: String, about: String, isPattern: Bool, isOn: Bool
        /// Patterns are hard to read, so those show their name.
        var title: String { isPattern ? id : trigger }
    }
    private func items(builtIn: Bool) -> [Item] {
        let v = model.values
        let names =
            builtIn ? Array(UserSnippet.builtIn.keys) : v.snippets.keys.filter { UserSnippet.builtIn[$0] == nil }
        return names.map { n in
            let f = SnippetForm.fields(n, v)
            return .init(
                id: n, trigger: f.prefix.string ?? f.prefix.strings.joined(separator: ", "),
                about: (f.body.string ?? f.body.strings.joined(separator: " ")).replacing(#/\s+/#, with: " "),
                isPattern: f.regex.isOn, isOn: (!builtIn || v.builtInSnippets) && v.snippets[n]?.enabled ?? true)
        }.filter { i in
            search.isEmpty || [i.id, i.trigger, i.about].contains { $0.localizedCaseInsensitiveContains(search) }
        }.sorted { ($0.title.lowercased(), $0.id) < ($1.title.lowercased(), $1.id) }
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).padding(8)
                List(selection: $chosen) {
                    let own = items(builtIn: false)
                    if !own.isEmpty { Section("Yours") { ForEach(own, content: row) } }
                    Section("Built-in") { ForEach(items(builtIn: true), content: row) }
                }
                Divider()
                HStack {
                    Toggle("Built-in snippets", isOn: model.bind(\.builtInSnippets)).toggleStyle(.checkbox)
                    Spacer()
                    Button(action: add) { Image(systemName: "plus") }.buttonStyle(.borderless).help("New snippet")
                        .accessibilityLabel("New snippet")
                }.padding(8)
            }.frame(width: 250).disabled(model.mistake != nil)
            Divider()
            if let n = chosen, UserSnippet.builtIn[n] != nil || model.values.snippets[n] != nil {
                SnippetForm(model: model, name: n, chosen: $chosen).id(n)
            } else {
                VStack {
                    if let m = model.mistake { Form { MistakeRow(text: m) }.formStyle(.grouped) }
                    Text("Choose a snippet").foregroundStyle(.secondary).frame(
                        maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
    private func row(_ i: Item) -> some View {
        HStack(spacing: 8) {
            Text(i.title).font(.system(size: 12, design: i.isPattern ? .default : .monospaced)).layoutPriority(1)
            Spacer(minLength: 0)
            Text(i.about).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
        }.lineLimit(1).truncationMode(.tail).opacity(i.isOn ? 1 : 0.4).help(i.isPattern ? i.trigger : i.id)
            .listRowSeparator(.hidden).tag(i.id)
    }
    private func add() {
        let n = SnippetForm.free("New snippet", model.values)
        Settings.change {
            $0.snippets[n] = .init(
                fields: Settings.pretty([
                    "prefix": "trigger", "body": "replacement", "math": true, "scope": "markdown, latex",
                ]))
        }
        search = ""
        chosen = n
    }
}

/// One snippet. Of a built-in one, only what is changed goes in the settings.
private struct SnippetForm: View {
    @ObservedObject var model: SettingsWindow.Model
    let name: String
    @Binding var chosen: String?
    @SwiftUI.State private var text = ""
    @FocusState private var typing: Bool
    static func fields(_ n: String, _ v: Settings.Values) -> JSON {
        JSON((UserSnippet.builtIn[n] ?? [:]).merging(v.snippets[n]?.values ?? [:]) { $1 })
    }
    static func free(_ n: String, _ v: Settings.Values) -> String {
        var name = n
        var i = 2
        while UserSnippet.builtIn[name] != nil || v.snippets[name] != nil {
            name = "\(n) \(i)"
            i += 1
        }
        return name
    }
    private var fields: JSON { Self.fields(name, model.values) }
    private var mine: Settings.ForSnippet { model.values.snippets[name] ?? .init() }
    private var original: [String: Any]? { UserSnippet.builtIn[name] }
    private var replacement: String { fields.body.string ?? fields.body.strings.joined(separator: "\n") }
    private func set(_ key: String, _ value: Any) {
        guard let all = fields.raw as? [String: Any] else { return }
        let changed = all.merging([key: value]) { $1 }.filter { k, v in
            if let o = original?[k] as? NSObject { return !o.isEqual(v) }
            return !["" as NSObject, false as NSObject].contains { $0.isEqual(v) }
        }
        change { $0.fields = changed.isEmpty ? nil : Settings.pretty(changed) }
    }
    private func change(_ f: (inout Settings.ForSnippet) -> Void) {
        var s = mine
        f(&s)
        Settings.change { $0.snippets[name] = s == .init() ? nil : s }
    }
    private func toggle(_ key: String) -> Binding<Bool> {
        .init {
            fields[key].isOn
        } set: {
            set(key, $0)
        }
    }
    private var wrong: String? {
        if fields.regex.isOn, let p = fields.prefix.string, (try? NSRegularExpression(pattern: p)) == nil {
            return "This pattern has a mistake, so the snippet isn't used."
        }
        return nil
    }
    var body: some View {
        Form {
            if let m = model.mistake { MistakeRow(text: m) }
            Group {
                Section {
                    if original == nil {
                        Draft("Name", prompt: "", value: name, apply: rename)
                    } else {
                        LabeledContent("Name", value: name)
                    }
                    Toggle(
                        "Use this snippet",
                        isOn: .init {
                            mine.enabled
                        } set: { on in
                            change { $0.enabled = on }
                        }
                    ).disabled(original != nil && !model.values.builtInSnippets)
                }
                Section {
                    Draft("Trigger", prompt: "", value: fields.prefix.string ?? "", mono: true) { s in
                        // A pattern can be tried again, but nothing at all would match everywhere.
                        if !s.isEmpty, s != fields.prefix.string { set("prefix", s) }
                    }.disabled(fields.prefix.string == nil)
                    if let wrong { Text(wrong).font(.callout).foregroundStyle(.red) }
                    LabeledContent {
                        TextEditor(text: $text).font(.system(size: 12, design: .monospaced)).focused($typing)
                            .multilineTextAlignment(.leading).frame(height: text.contains("\n") ? 112 : 38)
                            .scrollContentBackground(.hidden).padding(4).background(
                                .quinary, in: .rect(cornerRadius: 6)
                            ).accessibilityLabel("Replacement").frame(width: 300)
                    } label: {
                        Text("Replacement")
                        Text("Tab goes through $1, $2 and so on, then to $0.")
                    }
                }
                Section {
                    Picker(
                        "Works",
                        selection: .init {
                            let m = fields.math
                            return m.string ?? (!m.exists ? "anywhere" : m.isOn ? "math" : "text")
                        } set: { (s: String) in
                            set("math", s == "math" || s == "text" ? s == "math" : s as Any)
                        }
                    ) {
                        Text("Everywhere").tag("anywhere")
                        Text("In formulas").tag("math")
                        Text("In formulas on their own lines").tag("display")
                        Text("In formulas between words").tag("inline")
                        Text("Outside formulas").tag("text")
                    }
                    Draft("Languages", prompt: "All", value: fields.scope.string ?? "") { s in
                        if s != fields.scope.string ?? "" { set("scope", s) }
                    }
                    Toggle(isOn: toggle("auto")) {
                        Text("Expand while typing")
                        Text("Otherwise it is offered with the completions.").font(.callout).foregroundStyle(.secondary)
                    }
                    Toggle("Only as a word of its own", isOn: toggle("word"))
                    Toggle("Trigger is a regular expression", isOn: toggle("regex"))
                    LabeledContent("Priority") {
                        HStack(spacing: 6) {
                            Text("\(fields.priority.int ?? 0)").monospacedDigit().foregroundStyle(.secondary)
                            Stepper(
                                "Priority",
                                value: .init {
                                    fields.priority.int ?? 0
                                } set: {
                                    set("priority", $0)
                                }, in: -9...9
                            ).labelsHidden()
                        }
                    }
                }
                Section {
                    HStack {
                        Spacer()
                        Button(original == nil ? "Delete Snippet" : "Restore Original") {
                            typing = false
                            Settings.change { $0.snippets[name] = nil }
                            text = replacement
                        }.disabled(original != nil && mine == .init())
                    }
                }
            }.disabled(model.mistake != nil)
        }.formStyle(.grouped).onAppear { text = replacement }.onChange(of: replacement) { text = replacement }
            .onChange(of: typing) { if !typing { apply() } }.onDisappear(perform: apply)
    }
    private func apply() {
        // A deleted snippet stays deleted.
        guard original != nil || Settings.values.snippets[name] != nil, text != replacement else { return }
        if text.isEmpty { text = replacement } else { set("body", text) }
    }
    private func rename(_ s: String) {
        let s = s.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, s != name, Settings.values.snippets[name] != nil else { return }
        let n = Self.free(s, model.values)
        Settings.change { $0.snippets[n] = $0.snippets.removeValue(forKey: name) }
        chosen = n
    }
}

/// A text field that applies when the user is done with it.
private struct Draft: View {
    let title: String, prompt: String, value: String, mono: Bool, apply: (String) -> Void
    @SwiftUI.State private var text: String
    @FocusState private var focused: Bool
    init(_ t: String, prompt p: String, value v: String, mono m: Bool = false, apply a: @escaping (String) -> Void) {
        title = t
        prompt = p
        value = v
        mono = m
        apply = a
        _text = SwiftUI.State(initialValue: v)
    }
    var body: some View {
        TextField(text: $text, prompt: Text(prompt)) { Text(title).font(.body) }
            .font(mono ? .system(size: 12, design: .monospaced) : .body).focused($focused).onSubmit { apply(text) }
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
