import AppKit

/// A tab of editable excerpts with a bar above them.
class ExcerptsView: FillView {
    let excerpts: Excerpts, editor: EditorView
    var changed: () -> Void = {}
    var title: String { "" }
    init(_ name: String, root: URL?) {
        excerpts = Excerpts(name: name, root: root)
        editor = EditorView(excerpts.document, excerpts: excerpts)
        super.init(Theme.background)
        translatesAutoresizingMaskIntoConstraints = true
    }
    required init?(coder: NSCoder) { fatalError() }
    func build(_ top: FillView) {
        top.bottomLine = true
        addWide([top, editor])
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor), editor.topAnchor.constraint(equalTo: top.bottomAnchor),
            editor.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    func shutDown() { changed = {} }
}
