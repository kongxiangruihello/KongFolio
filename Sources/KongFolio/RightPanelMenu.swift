import SwiftUI
import UniformTypeIdentifiers

struct SidePanelCloseButton: View {
    let title: String
    let close: () -> Void

    var body: some View {
        Button(action: close) {
            AppIcon("xmark", tone: .secondary)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .help(title)
        .accessibilityLabel(title)
    }
}

struct LeftPanelActions: View {
    @ObservedObject var store: WorkspaceStore
    @AppStorage(LayoutKeys.inspector) private var inspector = true
    @AppStorage(LayoutKeys.sidebar) private var sidebar = true

    var body: some View {
        Button("页面导航") {
            inspector = false
            sidebar = true
            store.activeWorkspace?.showsPageThumbnails = false
            store.activeWorkspace?.pageEditing053 = false
        }
        Button("PDF 属性与标注") {
            store.readingMode = false
            inspector = true
            store.activeWorkspace?.showsPageThumbnails = false
            store.activeWorkspace?.pageEditing053 = false
        }.disabled(store.activeWorkspace == nil)
        Button("隐藏左侧导航") {
            inspector = false
            sidebar = false
            store.activeWorkspace?.showsPageThumbnails = false
            store.activeWorkspace?.pageEditing053 = false
        }
    }
}

struct ReadingExcerptActions: View {
    @ObservedObject var store: WorkspaceStore

    var body: some View {
        Button("追加选中文字到上一条摘录") { store.commandWorkspace?.appendSelectionToLastExcerpt() }
            .disabled(!store.canSearchPDF || store.lastTextExcerpt == nil)
        Menu("框选并识别文字") {
            ForEach(ReadingImageOCRMode.allCases) { mode in
                Button(mode.rawValue) { store.startReadingRegionCapture(ocr:mode) }
            }
        }.disabled(!store.canSearchPDF)
    }
}

struct RightReadingPanelLayout<Content: View>: View {
    @ObservedObject var store: WorkspaceStore
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme
    private var ink: Color { ShelfInk.jade(scheme) }
    @State private var excerptDropTargeted = false
    @State private var reviewing = false
    @State private var showsPageRecords = false
    @State private var reviewBook: String?
    @State private var reviewBatch = Set<String>()


    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let split = store.activeWorkspace?.splitPartner != nil && LayoutMetrics.showsSplit(width:width)
            let comments = store.rightPDFCommentView != nil
            let docked = comments || width >= (split ? 1080 : 560)
            HSplitView {
                content().frame(minWidth:240,maxWidth:.infinity,maxHeight:.infinity)
                if showsPanel && docked {
                    displayedPanel.frame(minWidth: comments ? 200 : 280,
                                         idealWidth: comments ? 255 : 330, maxWidth: 400)
                }
            }
            .overlay(alignment:.trailing) {
                if showsPanel && !docked {
                    displayedPanel.frame(width:min(370,max(260,width-44)))
                        .shadow(color:.black.opacity(0.18),radius:8,x:-3)
                }
            }
        }
    }

    private var showsPanel: Bool {
        store.activeWorkspace?.selectedPageText != nil || store.rightReadingPanelVisible
    }

    @ViewBuilder private var displayedPanel: some View {
        if let view = store.rightPDFCommentView, let editor = view.commentEditor {
            PDFCommentOptions(draft: editor.draft, save: { view.commitCommentEditor() },
                              cancel: { view.dismissCommentEditor() }, close: { store.closeRightReadingPanel() })
        } else if let workspace = store.activeWorkspace, let selection = workspace.pageTextSelection,
           let block = workspace.selectedPageText {
            VStack {
                PDFPageTextEditor(editing: block, insert: { text, size, color in
                    try workspace.updatePageContentText(selection, input: text, size: size, color: color)
                }, cancel: { workspace.pageTextSelection = nil })
                .id(selection)
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))
        } else {
            panel
        }
    }

    private var panelControls: some View {
        HStack(spacing:6) {
            panelTab("搜索",selected:!showsPageRecords && store.rightPDFSearchWorkspace != nil) { showsPageRecords = false;store.openPDFSearch() }
                .disabled(!store.canSearchPDF)
            panelTab("摘录",selected:!showsPageRecords && isSelected(.excerpts)) { showsPageRecords = false;store.showReadingPanel(.excerpts) }
            panelTab("笔记",selected:!showsPageRecords && isSelected(.notes)) { showsPageRecords = false;store.showReadingPanel(.notes) }
            panelTab("全部资料",selected:!showsPageRecords && isSelected(.search)) { showsPageRecords = false;store.showReadingPanel(.search) }
            Button { showsPageRecords.toggle(); reviewing = false } label: {
                AppIcon("doc.text.magnifyingglass").foregroundStyle(showsPageRecords ? Color.accentColor : Color.secondary)
            }.buttonStyle(.borderless).help("查看本页已有记录").accessibilityLabel("查看本页已有记录")
                .disabled(store.commandWorkspace?.readingJournalPath == nil || !store.canSearchPDF)
            if store.showReadingDesk {
                Button { store.openReadingDesk(store.readingDeskSection,window:true) } label: { AppIcon("arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderless).help("在独立窗口打开阅读资料").accessibilityLabel("在独立窗口打开阅读资料")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var panel: some View {
        VStack(spacing:0) {
            HStack(spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    panelControls
                    ScrollView(.horizontal, showsIndicators: false) { panelControls }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SidePanelCloseButton(title: "关闭右侧面板") {
                    showsPageRecords = false
                    reviewing = false
                    store.closeRightReadingPanel()
                }
            }.font(.system(size:12)).padding(.horizontal,8).padding(.vertical,6).background(ink.opacity(0.035))
            Divider()
            if !showsPageRecords && isSelected(.notes) {
                RecordMasthead(seal:"记",title:"阅读笔记") {
                    if store.readingDeskSection == .notes {
                        Button { store.newReadingNote() } label: { Label("新建",systemImage:"plus") }
                            .buttonStyle(.borderless).help("新建笔记").accessibilityLabel("新建笔记")
                            .disabled(store.journal.unreadable)
                    }
                }.padding(.horizontal,10).padding(.top,4)
            }
            if showsPageRecords,let workspace = store.commandWorkspace,workspace.count > 0 {
                ReadingPageRecordsPane(store:store,workspace:workspace,journal:store.journal) { showsPageRecords = false }.id(workspace.id)
            } else if store.showReadingDesk {
                if store.readingDeskSection == .excerpts {
                    if reviewing {
                        ReadingExcerptReviewPane(store:store,journal:store.journal,initialPath:reviewBook,batchPaths:reviewBatch) { reviewing = false }
                    } else { excerptDropArea }
                } else {
                    ReadingDeskView(store:store,journal:store.journal,section:$store.readingDeskSection,compact:true)
                }
            } else if let workspace = store.rightPDFSearchWorkspace {
                ReadingSidebar(workspace:workspace,searchOnly:true).id(workspace.id).padding(.top,10)
            }
        }.frame(maxHeight:.infinity).background(ShelfInk.paper(scheme))
            .tint(ink).accentColor(ink)
            .environment(\.toolbarIconTone,ink)
            .environment(\.isReadingDesk,isSelected(.notes) || isSelected(.excerpts))
            .onChange(of:store.readingExcerptFeedback?.id) { _,id in if id != nil { showsPageRecords = false; reviewing = false } }
            .onChange(of:store.readingDeskSection) { _,_ in showsPageRecords = false }
            .onChange(of:store.homeSearchRequest) { _,request in
                guard let request, request.search.scope == .notes || request.search.scope == .excerpts else { return }
                showsPageRecords = false
                reviewing = false
            }
            .onChange(of:store.pdfSearchWorkspaceID) { _,id in if id != nil { showsPageRecords = false } }
    }
    private var excerptDropArea: some View {
        VStack(spacing:0) {
            RecordMasthead(seal:"摘",title:"文献摘录") {
                Button("连续核对摘录") {
                    reviewBook = store.commandWorkspace?.readingJournalPath
                    reviewBatch = Set(store.readingBatch?.entries.map{ReadingBookIdentity.key($0.path)} ?? [])
                    reviewing = true
                }.disabled(store.commandWorkspace?.readingJournalPath == nil && store.readingBatch == nil)
                Menu { ReadingExcerptActions(store:store) } label: { AppIcon("ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("更多摘录操作").accessibilityLabel("更多摘录操作")
            }.padding(.horizontal,10).padding(.top,4)
            if store.acceptsPDFExcerptDrop && store.canSearchPDF {
                Label(excerptDropTargeted ? "松手保存摘录" : "把 PDF 选中的文字拖到这里",appIcon:"text.quote")
                    .font(.caption)
                    .foregroundStyle(excerptDropTargeted ? Color.accentColor : Color.secondary)
                    .frame(maxWidth:.infinity)
                    .padding(.vertical,8)
                    .background(ink.opacity(excerptDropTargeted ? 0.16 : 0.04),in:RoundedRectangle(cornerRadius:5))
                    .overlay { RoundedRectangle(cornerRadius:5).stroke(ink.opacity(0.35),style:StrokeStyle(lineWidth:1,dash:[4,3])).allowsHitTesting(false) }
                    .padding(.horizontal,10).padding(.top,4)
            }
            ReadingDeskView(store:store,journal:store.journal,section:$store.readingDeskSection,compact:true)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .contentShape(Rectangle())
        .overlay {
            if excerptDropTargeted {
                RoundedRectangle(cornerRadius:6).strokeBorder(Color.accentColor,lineWidth:2).allowsHitTesting(false)
            }
        }
        .onDrop(of:[UTType.kongFolioPDFExcerpt],isTargeted:$excerptDropTargeted) { providers in
            guard store.acceptsPDFExcerptDrop, store.pendingPDFExcerptDrag != nil,
                  let provider = providers.first(where:{ $0.hasItemConformingToTypeIdentifier(UTType.kongFolioPDFExcerpt.identifier) }) else { return false }
            provider.loadDataRepresentation(forTypeIdentifier:UTType.kongFolioPDFExcerpt.identifier) { [weak store] data,_ in
                guard let data, data.count == 36, let text = String(data:data,encoding:.utf8),
                      let token = UUID(uuidString:text) else { return }
                Task { @MainActor in _ = store?.acceptPDFExcerptDrop(token) }
            }
            return true
        }
    }

    private func isSelected(_ section: ReadingDeskSection) -> Bool {
        store.showReadingDesk && (store.readingDeskSection == section ||
                                  (section == .notes && store.readingDeskSection == .essays))
    }

    private func panelTab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Text(title).fontWeight(selected ? .semibold : .regular).fixedSize()
                .padding(.horizontal,4).padding(.vertical,3)
                .foregroundStyle(selected ? ink : Color.secondary)
                .overlay(alignment:.bottom) { Rectangle().fill(selected ? ink : Color.clear).frame(height:2) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

extension WorkspaceStore {
    var rightPDFCommentView: DrawingPDFView? {
        guard let workspace = commandWorkspace, workspace.id == pdfCommentOptionsWorkspaceID,
              let view = workspace.pdfView as? DrawingPDFView, view.commentEditor != nil else { return nil }
        return view
    }

    var rightReadingPanelVisible: Bool { rightPDFCommentView != nil || showReadingDesk || rightPDFSearchWorkspace != nil }

    func toggleRightReadingPanel() {
        if let workspace = commandWorkspace, let view = workspace.pdfView as? DrawingPDFView,
           view.commentEditor != nil, rightPDFCommentView == nil {
            pdfCommentOptionsWorkspaceID = workspace.id
        } else if rightReadingPanelVisible {
            closeRightReadingPanel()
        } else if !lastRightPanelWasSearch || !openPDFSearch() {
            showReadingPanel(readingDeskSection)
        }
    }
}
