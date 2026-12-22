import Foundation

extension Pane {
    func togglePin(_ tab: EditorTab) {
        guard let position = tabs.firstIndex(where: { $0 === tab }) else { return }
        tab.isPinned.toggle()
        tabs.remove(at: position)
        tabs.insert(tab, at: tabs.firstIndex(where: { !$0.isPinned }) ?? tabs.count)
    }
}
