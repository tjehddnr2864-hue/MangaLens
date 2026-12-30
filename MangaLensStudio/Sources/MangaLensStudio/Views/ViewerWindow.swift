import AppKit
import SwiftUI

/// 번역 완료 작품 전용 뷰어 창.
/// 가로 1쪽, 가로 2쪽(펼침면, 표지 단독 옵션), 세로 스크롤 보기 + RTL/LTR + 북마크/즐겨찾기 지원.
struct ViewerWindow: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.openWindow) private var openWindow
    let launch: ViewerLaunch

    @State private var mode: ViewerMode = .singlePage
    @State private var currentPage: Int = 0
    @State private var rightToLeft: Bool = true
    @State private var coverSingle: Bool = true
    @State private var showOriginal: Bool = false
    @State private var zoom: Double = 1.0
    @State private var showBookmarks: Bool = false
    @State private var showFavoritePopover: Bool = false
    @State private var showBookmarkPopover: Bool = false
    @State private var showTagPopover: Bool = false
    @State private var drawerFolderFilter: UUID? = nil
    @State private var drawerShowAll: Bool = true
    @State private var newBookmarkNote: String = ""
    @State private var newBookmarkFolderID: UUID? = nil
    @State private var scrollTargetPage: Int? = nil
    @State private var hostWindow: NSWindow? = nil
    @State private var keyMonitor: Any? = nil

    private var work: WorkItem? {
        store.works.first { $0.id == launch.workID }
    }

    var body: some View {
        Group {
            if let work {
                VStack(spacing: 0) {
                    viewerToolbar(work)
                    Divider()
                    HStack(spacing: 0) {
                        viewerCanvas(work)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if showBookmarks {
                            Divider()
                            bookmarkDrawer(work)
                                .frame(width: 240)
                        }
                    }
                    if mode != .verticalScroll && work.pages.count > 1 {
                        Divider()
                        bottomNavigator(work)
                    }
                }
                .navigationTitle("\(work.title) (\(currentPage + 1)/\(work.pages.count))")
                .background(WindowAccessor { win in
                    if hostWindow !== win { hostWindow = win }
                })
                .onAppear {
                    let initial = launch.initialPage ?? work.lastReadPageIndex
                    currentPage = max(0, min(work.pages.count - 1, initial))
                    installKeyMonitor()
                }
                .onDisappear {
                    if let keyMonitor {
                        NSEvent.removeMonitor(keyMonitor)
                        self.keyMonitor = nil
                    }
                }
                .onChange(of: currentPage) { _, newValue in
                    store.updateLastRead(workID: work.id, pageIndex: newValue)
                }
            } else {
                ContentUnavailableView("작품을 찾을 수 없습니다", systemImage: "exclamationmark.triangle")
            }
        }
    }

    private func viewerToolbar(_ work: WorkItem) -> some View {
        HStack(spacing: 10) {
            Picker("보기 방식", selection: $mode) {
                ForEach(ViewerMode.allCases) { m in
                    Text(m.title).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 260)

            if mode != .verticalScroll {
                Toggle(rightToLeft ? "우→좌" : "좌→우", isOn: $rightToLeft)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("페이지 넘김 방향 전환")
            }
            if mode == .doublePage {
                Toggle("표지 단독", isOn: $coverSingle)
                    .toggleStyle(.button)
                    .controlSize(.small)
            }

            Toggle("원본 보기", isOn: $showOriginal)
                .toggleStyle(.button)
                .controlSize(.small)

            Spacer()

            HStack(spacing: 4) {
                Button("-") { zoom = max(0.5, zoom - 0.15) }.controlSize(.small)
                Text("\(Int(zoom * 100))%").font(.caption).monospacedDigit().frame(width: 40)
                Button("+") { zoom = min(3.0, zoom + 0.15) }.controlSize(.small)
                Button("맞춤") { zoom = 1.0 }.controlSize(.small)
            }

            Divider().frame(height: 18)

            Button {
                openWindow(id: "editor", value: EditorLaunch(workID: work.id, pageIndex: currentPage))
            } label: {
                Label("역식 편집", systemImage: "pencil")
            }
            .controlSize(.small)

            Button {
                showTagPopover = true
            } label: {
                Image(systemName: work.tags.isEmpty ? "tag" : "tag.fill")
                    .foregroundStyle(work.tags.isEmpty ? .primary : Color.accentColor)
            }
            .help("작품 태그 편집")
            .popover(isPresented: $showTagPopover) {
                TagEditorPopover(workID: work.id) { showTagPopover = false }
                    .environmentObject(store)
            }

            Button {
                showFavoritePopover = true
            } label: {
                Image(systemName: work.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(work.isFavorite ? .yellow : .primary)
            }
            .help("작품 즐겨찾기 및 폴더 지정")
            .popover(isPresented: $showFavoritePopover) {
                FavoritePickerPopover(work: work) { showFavoritePopover = false }
                    .environmentObject(store)
            }

            let isBookmarked = work.bookmarks.contains { $0.pageIndex == currentPage }
            Button {
                showBookmarkPopover = true
            } label: {
                Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                    .foregroundStyle(isBookmarked ? Color.accentColor : .primary)
            }
            .keyboardShortcut("d", modifiers: .command)
            .help("현재 페이지 북마크 및 폴더 지정 (⌘D)")
            .popover(isPresented: $showBookmarkPopover) {
                BookmarkPickerPopover(work: work, pageIndex: currentPage) { showBookmarkPopover = false }
                    .environmentObject(store)
            }

            Button {
                showBookmarks.toggle()
            } label: {
                Label("북마크 (\(work.bookmarks.count))", systemImage: "list.bullet")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder
    private func viewerCanvas(_ work: WorkItem) -> some View {
        switch mode {
        case .singlePage:
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    pageImageView(work: work, index: currentPage, maxSize: CGSize(width: geo.size.width * zoom, height: geo.size.height * zoom))
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
            }

        case .doublePage:
            GeometryReader { geo in
                let pair = spreadIndices(for: currentPage, total: work.pages.count)
                let ordered = rightToLeft ? pair.reversed() : pair
                ScrollView([.horizontal, .vertical]) {
                    HStack(spacing: 4) {
                        ForEach(ordered, id: \.self) { idx in
                            pageImageView(
                                work: work,
                                index: idx,
                                maxSize: CGSize(width: (geo.size.width / Double(max(1, ordered.count))) * zoom, height: geo.size.height * zoom)
                            )
                        }
                    }
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
            }

        case .verticalScroll:
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 10) {
                            ForEach(work.pages) { page in
                                pageImageView(work: work, index: page.index, maxSize: CGSize(width: min(geo.size.width - 24, 980) * zoom, height: .infinity))
                                    .id(page.index)
                                    .onAppear { currentPage = page.index }
                            }
                        }
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                    }
                    .background(Color(nsColor: .underPageBackgroundColor))
                    .onAppear {
                        proxy.scrollTo(currentPage, anchor: .top)
                    }
                    .onChange(of: scrollTargetPage) { _, target in
                        guard let target else { return }
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(target, anchor: .top)
                        }
                        scrollTargetPage = nil
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func pageImageView(work: WorkItem, index: Int, maxSize: CGSize) -> some View {
        if work.pages.indices.contains(index) {
            let page = work.pages[index]
            let url = store.imageURL(for: work, page: page, original: showOriginal)
            let rev = store.renderRevision
            if let nsImage = NSImage(contentsOf: url) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: maxSize.width, maxHeight: maxSize.height)
                    .id("\(index)-\(showOriginal)-\(rev)")
            } else {
                Text("이미지를 불러올 수 없습니다 (\(index + 1)쪽)")
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
    }

    private func bottomNavigator(_ work: WorkItem) -> some View {
        HStack(spacing: 12) {
            Button(rightToLeft ? "다음 쪽" : "이전 쪽") {
                rightToLeft ? goNext(work) : goPrevious(work)
            }
            .controlSize(.small)

            Slider(
                value: Binding(
                    get: { Double(currentPage) },
                    set: { currentPage = Int($0.rounded()) }
                ),
                in: 0...Double(max(1, work.pages.count - 1)),
                step: 1
            )

            Text("\(currentPage + 1) / \(work.pages.count)")
                .font(.caption)
                .monospacedDigit()
                .frame(width: 64)

            Button(rightToLeft ? "이전 쪽" : "다음 쪽") {
                rightToLeft ? goPrevious(work) : goNext(work)
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func bookmarkDrawer(_ work: WorkItem) -> some View {
        let filtered = drawerShowAll
            ? work.bookmarks
            : work.bookmarks.filter { $0.folderID == drawerFolderFilter }

        return VStack(alignment: .leading, spacing: 10) {
            Text("북마크")
                .font(.headline)
                .padding(.horizontal, 12)
                .padding(.top, 12)

            VStack(spacing: 6) {
                Picker("폴더", selection: $newBookmarkFolderID) {
                    Text("미분류").tag(UUID?.none)
                    ForEach(store.bookmarkFolders) { folder in
                        Text(folder.name).tag(UUID?.some(folder.id))
                    }
                }
                .labelsHidden()
                HStack(spacing: 6) {
                    TextField("메모 (선택)", text: $newBookmarkNote)
                        .textFieldStyle(.roundedBorder)
                    Button("저장") {
                        store.saveBookmark(
                            workID: work.id,
                            pageIndex: currentPage,
                            note: newBookmarkNote.trimmingCharacters(in: .whitespacesAndNewlines),
                            folderID: newBookmarkFolderID
                        )
                        newBookmarkNote = ""
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)

            if !store.bookmarkFolders.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        Button("전체") { drawerShowAll = true }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        Button("미분류") { drawerShowAll = false; drawerFolderFilter = nil }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        ForEach(store.bookmarkFolders) { folder in
                            Button(folder.name) { drawerShowAll = false; drawerFolderFilter = folder.id }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }

            if filtered.isEmpty {
                Spacer()
                Text("저장된 북마크가 없습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List(filtered) { bm in
                    HStack {
                        Button {
                            currentPage = bm.pageIndex
                            if mode == .verticalScroll { scrollTargetPage = bm.pageIndex }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text("\(bm.pageIndex + 1)쪽").font(.callout.bold())
                                    Text(store.bookmarkFolderName(for: bm.folderID))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if !bm.note.isEmpty {
                                    Text(bm.note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)

                        Button(role: .destructive) {
                            store.removeBookmark(workID: work.id, bookmarkID: bm.id)
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func spreadIndices(for index: Int, total: Int) -> [Int] {
        guard total > 0 else { return [] }
        if coverSingle && index == 0 { return [0] }
        let start: Int
        if coverSingle {
            start = index % 2 == 1 ? index : max(1, index - 1)
        } else {
            start = index - (index % 2)
        }
        return start + 1 < total ? [start, start + 1] : [start]
    }

    private func goNext(_ work: WorkItem) {
        let step = (mode == .doublePage && !(coverSingle && currentPage == 0)) ? 2 : 1
        currentPage = min(work.pages.count - 1, currentPage + step)
        if mode == .verticalScroll { scrollTargetPage = currentPage }
    }

    private func goPrevious(_ work: WorkItem) {
        let step = (mode == .doublePage && !(coverSingle && currentPage <= 1)) ? 2 : 1
        currentPage = max(0, currentPage - step)
        if mode == .verticalScroll { scrollTargetPage = currentPage }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = hostWindow, event.window === window else { return event }
            // 텍스트 입력 중(북마크 메모 등)에는 방향키를 가로채지 않는다.
            if window.firstResponder is NSTextView { return event }
            guard let work else { return event }
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            guard mods.isEmpty else { return event }

            switch event.keyCode {
            case 123: // ← 왼쪽 방향키: 쪽 넘기기
                if mode == .verticalScroll {
                    goPrevious(work)
                } else {
                    rightToLeft ? goNext(work) : goPrevious(work)
                }
                return nil
            case 124: // → 오른쪽 방향키: 쪽 넘기기
                if mode == .verticalScroll {
                    goNext(work)
                } else {
                    rightToLeft ? goPrevious(work) : goNext(work)
                }
                return nil
            case 126: // ↑ 위 방향키: 위로 스크롤
                scrollMainCanvas(by: -220, in: window)
                return nil
            case 125: // ↓ 아래 방향키: 아래로 스크롤
                scrollMainCanvas(by: 220, in: window)
                return nil
            case 49: // Space
                if mode == .verticalScroll {
                    scrollMainCanvas(by: 480, in: window)
                } else {
                    goNext(work)
                }
                return nil
            case 31: // O: 원본 토글
                showOriginal.toggle()
                return nil
            default:
                return event
            }
        }
    }

    private func scrollMainCanvas(by deltaY: CGFloat, in window: NSWindow) {
        guard let root = window.contentView else { return }
        // 뷰어 창에서 가장 넓은 NSScrollView(캔버스 영역)를 찾아 세로 스크롤한다.
        var scrollViews: [NSScrollView] = []
        func collect(_ view: NSView) {
            if let sv = view as? NSScrollView { scrollViews.append(sv) }
            for sub in view.subviews { collect(sub) }
        }
        collect(root)
        guard let canvasScroll = scrollViews.max(by: { ($0.bounds.width * $0.bounds.height) < ($1.bounds.width * $1.bounds.height) }),
              let docView = canvasScroll.documentView else { return }

        let clip = canvasScroll.contentView
        let visibleHeight = clip.bounds.height
        let docHeight = docView.bounds.height
        let maxY = max(0, docHeight - visibleHeight)
        let currentY = clip.bounds.origin.y
        let targetY: CGFloat
        if docView.isFlipped {
            targetY = min(maxY, max(0, currentY + deltaY))
        } else {
            targetY = min(maxY, max(0, currentY - deltaY))
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: targetY))
        }
        canvasScroll.reflectScrolledClipView(clip)
    }
}

private struct WindowAccessor: NSViewRepresentable {
    var onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onResolve(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(nsView.window) }
    }
}
