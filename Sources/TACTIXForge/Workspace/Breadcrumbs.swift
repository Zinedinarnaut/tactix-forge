import SwiftUI

struct Breadcrumbs: View {
    let tab: EditorTab
    let root: URL

    private var path: String {
        let url = tab.doc.url
        let path = url.path.hasPrefix(root.path + "/") ? String(url.path.dropFirst(root.path.count + 1)) : url.path
        return path.components(separatedBy: "/").joined(separator: "  ›  ")
    }

    var body: some View {
        let outline = tab.doc.currentOutline
        HStack(spacing: 7) {
            Image(systemName: "folder")
            Text(path).truncationMode(.middle).lineLimit(1).help(tab.doc.url.path)
            if !outline.symbols.isEmpty {
                Image(systemName: "chevron.right").font(.caption2)
                Menu {
                    ForEach(outline.symbols.prefix(250)) { item in
                        Button { tab.jump(line: item.first, column: 0) } label: {
                            Label("\(item.first + 1)    \(item.title)", systemImage: item.icon)
                        }
                    }
                } label: {
                    let current = outline.enclosing(tab.line)
                    Label(current?.title ?? "Document Symbols", systemImage: current?.icon ?? "list.bullet")
                        .lineLimit(1).truncationMode(.tail)
                }
                .menuStyle(.borderlessButton).frame(maxWidth: 284, alignment: .leading)
                .help("Jump to a declaration in this file")
            }
            Spacer(minLength: 2)
            Button { NSWorkspace.shared.activateFileViewerSelecting([tab.doc.url]) } label: {
                Image(systemName: "arrow.up.forward.square")
            }.help("Reveal in Finder").buttonStyle(.borderless)
        }.padding(.horizontal, 13).font(.caption).foregroundStyle(.secondary).frame(height: 27)
    }
}

struct StickyDeclaration: View {
    let tab: EditorTab
    var fontSize: Int
    var body: some View {
        if let item = tab.doc.currentOutline.enclosing(tab.firstVisibleLine),
           item.first < tab.firstVisibleLine, tab.line != tab.firstVisibleLine, tab.suggestions.isEmpty {
            Button { tab.jump(line: item.first, column: 0) } label: {
                HStack(spacing: 10) {
                    Text("\(item.first + 1)").foregroundStyle(.secondary)
                        .frame(width: (tab.view?.renderer.gutterWidth ?? 50) - 10, alignment: .trailing)
                    Text(item.title).lineLimit(1).padding(.leading, 13)
                    Spacer(minLength: 2)
                }.padding(.trailing, 17)
                .font(.system(size: CGFloat(fontSize), design: .monospaced))
                .frame(height: tab.view?.lineHeight ?? 22)
                .background(.regularMaterial)
                .overlay(alignment: .bottom) { Divider() }
            }.buttonStyle(.plain).help("Go to enclosing declaration")
        }
    }
}
