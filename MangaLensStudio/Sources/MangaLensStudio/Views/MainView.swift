import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum SidebarSection: String, CaseIterable, Identifiable {
    case translate = "번역 작업"
    case library = "라이브러리"
    case favorites = "즐겨찾기"
    case bookmarks = "북마크"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .translate: "wand.and.stars"
        case .library: "books.vertical"
        case .favorites: "star.fill"
        case .bookmarks: "bookmark.fill"
        }
    }
}

struct MainView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var engine: TranslationEngine
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    @State private var selection: SidebarSection = .translate
    @State private var isDropTargeted: Bool = false
    @State private var librarySearch: String = ""
    @State private var favoritePickerWorkID: UUID?
    @State private var tagPickerWorkID: UUID?
    @State private var selectedTagFilter: String? = nil
    @State private var selectedFavFolder: FolderFilter = .all
    @State private var selectedBmFolder: FolderFilter = .all
    @State private var newFavFolderName: String = ""
    @State private var newBmFolderName: String = ""

    private enum FolderFilter: Hashable {
        case all
        case uncategorized
        case folder(UUID)
    }

    var body: some View {
        NavigationSplitView {
            List(SidebarSection.allCases, selection: $selection) { section in
                Label(section.rawValue, systemImage: section.icon)
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 195)
        } detail: {
            VStack(spacing: 0) {
                topControlBar
                Divider()
                Group {
                    switch selection {
                    case .translate: translateWorkspace
                    case .library: libraryView(onlyFavorites: false)
                    case .favorites: libraryView(onlyFavorites: true)
                    case .bookmarks: bookmarksView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 메인 상단 모델 / OCR / 언어 선택 바

    private var topControlBar: some View {
        HStack(spacing: 12) {
            // 번역 API & 모델 선택
            HStack(spacing: 6) {
                Text("번역 모델")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if store.providers.isEmpty {
                    Button("API 연결 필요 (설정)") { openSettings() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                } else {
                    Picker("연결", selection: Binding(
                        get: { store.settings.translationProviderID },
                        set: { newID in
                            store.settings.translationProviderID = newID
                            store.settings.translationModelID = store.provider(for: newID)?.model ?? ""
                            store.save()
                        }
                    )) {
                        ForEach(store.providers) { p in
                            Text(p.name).tag(p.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 150)

                    let models = availableModels(for: store.settings.translationProviderID)
                    let split = CatalogModel.partitioned(models)
                    Picker("모델", selection: Binding(
                        get: { store.settings.translationModelID },
                        set: { newModel in
                            store.settings.translationModelID = newModel
                            store.save()
                        }
                    )) {
                        if !split.recommended.isEmpty {
                            Section("추천 모델") {
                                ForEach(split.recommended) { m in
                                    Text(m.displayLabel(in: models)).tag(m.id)
                                }
                            }
                        }
                        if !split.others.isEmpty {
                            Section(split.recommended.isEmpty ? "모델" : "전체 모델") {
                                ForEach(split.others) { m in
                                    Text(m.displayLabel(in: models)).tag(m.id)
                                }
                            }
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }
            }

            Divider().frame(height: 18)

            // OCR 방식 선택
            HStack(spacing: 6) {
                Text("OCR")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("OCR 방식", selection: Binding(
                    get: { store.settings.ocrMode },
                    set: { store.settings.ocrMode = $0; store.save() }
                )) {
                    ForEach(OCRMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 190)
            }

            Divider().frame(height: 18)

            // 번역 언어
            HStack(spacing: 6) {
                Text("번역 언어")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("번역 언어", selection: Binding(
                    get: { store.settings.targetLanguage },
                    set: { store.settings.targetLanguage = $0; store.save() }
                )) {
                    ForEach(TargetLanguage.allCases) { lang in
                        Text(lang.title).tag(lang)
                    }
                }
                .labelsHidden()
                .frame(width: 110)
            }

            if !store.glossaries.isEmpty {
                Divider().frame(height: 18)
                HStack(spacing: 6) {
                    Text("용어집")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("용어집", selection: Binding(
                        get: { store.settings.activeGlossaryID },
                        set: { store.settings.activeGlossaryID = $0; store.save() }
                    )) {
                        Text("기본").tag(UUID?.none)
                        ForEach(store.glossaries) { g in
                            Text(g.name).tag(UUID?.some(g.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 130)
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Text("워커 \(store.settings.effectiveWorkerCores)코어")
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                    .foregroundStyle(.secondary)
                if store.dailySpend.usd > 0 || store.dailySpend.unknownCalls > 0 {
                    Text(store.dailySpend.usd > 0 ? String(format: "오늘 $%.4f", store.dailySpend.usd) : "오늘 \(store.dailySpend.unknownCalls)호출")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                openSettings()
            } label: {
                Label("API 설정", systemImage: "key.fill")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func availableModels(for providerID: String) -> [CatalogModel] {
        guard let provider = store.provider(for: providerID) else { return [] }
        var list = store.catalogs[providerID] ?? []
        if !provider.model.isEmpty && !list.contains(where: { $0.id == provider.model }) {
            list.insert(CatalogModel(id: provider.model, name: provider.model, group: "기본"), at: 0)
        }
        if !store.settings.translationModelID.isEmpty && !list.contains(where: { $0.id == store.settings.translationModelID }) {
            list.insert(CatalogModel(id: store.settings.translationModelID, name: store.settings.translationModelID, group: "선택됨"), at: 0)
        }
        return list
    }

    // MARK: - 번역 작업 화면

    private var translateWorkspace: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 파일 / 다중 ZIP 업로드 영역
            VStack(spacing: 10) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary)
                Text("이미지(PNG/JPG/WEBP) 또는 ZIP 파일을 여기로 드래그하세요")
                    .font(.headline)
                Text("여러 ZIP 파일을 올리면 각 ZIP별로 번역 후 <원본이름>_\(store.settings.targetLanguage.code).zip 으로 자동 재압축됩니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("이미지 / ZIP 파일 선택…") { pickFiles() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.4))
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers)
            }

            // 작업 대기열
            HStack {
                Text("작업 목록 (\(engine.jobs.count))")
                    .font(.headline)
                Spacer()
                if engine.isProcessing {
                    Button("전체 취소", role: .destructive) { engine.cancelAll() }
                        .controlSize(.small)
                }
                if engine.jobs.contains(where: { $0.status != .running && $0.status != .queued }) {
                    Button("완료 항목 지우기") { engine.clearFinishedJobs() }
                        .controlSize(.small)
                }
            }

            if engine.jobs.isEmpty {
                ContentUnavailableView("진행 중인 작업이 없습니다", systemImage: "tray", description: Text("위에 이미지나 ZIP 파일을 올려 번역을 시작하세요."))
            } else {
                List(engine.jobs) { job in
                    jobRow(job)
                }
                .listStyle(.inset)
            }
        }
        .padding(16)
    }

    private func jobRow(_ job: TranslationJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: job.sourceKind == .zip ? "doc.zipper" : "photo.on.rectangle")
                    .foregroundStyle(.secondary)
                Text(job.title)
                    .font(.headline)
                Text("[\(job.targetLanguage.code)]")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(job.status.label)
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(statusColor(job.status).opacity(0.15), in: Capsule())
                    .foregroundStyle(statusColor(job.status))
            }

            if job.totalPages > 0 {
                ProgressView(value: Double(job.completedPages), total: Double(job.totalPages))
            }

            HStack(spacing: 12) {
                Text("\(job.completedPages) / \(job.totalPages)쪽")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let elapsed = job.elapsedSeconds {
                    Text(String(format: "%.1f초", elapsed))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let eta = job.etaSeconds {
                    Text(String(format: "남은 약 %.0f초", eta))
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
                if job.inputTokens > 0 || job.outputTokens > 0 {
                    Text("토큰: 입력 \(job.inputTokens) / 출력 \(job.outputTokens)\(job.reasoningTokens > 0 ? " / 추론 \(job.reasoningTokens)" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if job.estimatedUsd > 0 {
                    Text(String(format: "예상 $%.4f", job.estimatedUsd))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if job.status == .running || job.status == .queued {
                    Button("일시정지") { engine.pauseJob(id: job.id) }
                        .controlSize(.small)
                    Button("취소", role: .destructive) { engine.cancelJob(id: job.id) }
                        .controlSize(.small)
                } else if job.status == .paused {
                    Button("재개") { engine.resumeOrRetryJob(id: job.id) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button("취소", role: .destructive) { engine.cancelJob(id: job.id) }
                        .controlSize(.small)
                } else if job.status == .failed || job.status == .cancelled {
                    Button("이어서 재시도") { engine.resumeOrRetryJob(id: job.id) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                if let zipPath = job.outputZipPath {
                    Button("출력 위치 열기") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: zipPath)])
                    }
                    .controlSize(.small)
                }
                if let workID = job.workID {
                    Button("뷰어로 보기") {
                        openWindow(id: "viewer", value: ViewerLaunch(workID: workID))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if let err = job.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }

    private func statusColor(_ status: JobStatus) -> Color {
        switch status {
        case .queued: .secondary
        case .running: .blue
        case .paused: .purple
        case .completed: .green
        case .failed: .red
        case .cancelled: .orange
        }
    }

    // MARK: - 라이브러리 / 즐겨찾기 화면

    private func libraryView(onlyFavorites: Bool) -> some View {
        let baseItems = onlyFavorites ? store.works.filter(\.isFavorite) : store.works
        let folderFiltered: [WorkItem] = {
            guard onlyFavorites else { return baseItems }
            switch selectedFavFolder {
            case .all: return baseItems
            case .uncategorized: return baseItems.filter { $0.favoriteFolderID == nil }
            case .folder(let id): return baseItems.filter { $0.favoriteFolderID == id }
            }
        }()
        let query = librarySearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let searchFiltered = query.isEmpty ? folderFiltered : folderFiltered.filter { work in
            work.title.lowercased().contains(query) || TagCatalog.workTags(work.tags, matches: query)
        }
        let items: [WorkItem] = if let activeTag = selectedTagFilter {
            searchFiltered.filter { $0.tags.contains { $0.caseInsensitiveCompare(activeTag) == .orderedSame } }
        } else {
            searchFiltered
        }

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("제목 또는 태그 검색 (#판타지, fantasy…)", text: $librarySearch)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)

                if let activeTag = selectedTagFilter {
                    HStack(spacing: 4) {
                        Text("태그: #\(activeTag)").font(.caption)
                        Button { selectedTagFilter = nil } label: {
                            Image(systemName: "xmark.circle.fill").font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
                }

                if onlyFavorites {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            folderChip("전체 (\(baseItems.count))", active: selectedFavFolder == .all) { selectedFavFolder = .all }
                            let uncatCount = baseItems.filter { $0.favoriteFolderID == nil }.count
                            folderChip("미분류 (\(uncatCount))", active: selectedFavFolder == .uncategorized) { selectedFavFolder = .uncategorized }
                            ForEach(store.favoriteFolders) { folder in
                                let cnt = baseItems.filter { $0.favoriteFolderID == folder.id }.count
                                folderChip("\(folder.name) (\(cnt))", active: selectedFavFolder == .folder(folder.id)) {
                                    selectedFavFolder = .folder(folder.id)
                                }
                                .contextMenu {
                                    Button("폴더 삭제", role: .destructive) {
                                        if selectedFavFolder == .folder(folder.id) { selectedFavFolder = .all }
                                        store.deleteFavoriteFolder(id: folder.id)
                                    }
                                }
                            }
                        }
                    }

                    HStack(spacing: 4) {
                        TextField("새 폴더", text: $newFavFolderName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)
                            .onSubmit { createFavFolder() }
                        Button("+") { createFavFolder() }
                            .controlSize(.small)
                            .disabled(newFavFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    Spacer()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if items.isEmpty {
                ContentUnavailableView(
                    onlyFavorites ? "이 폴더에 즐겨찾기한 작품이 없습니다" : "번역 완료된 작품이 없습니다",
                    systemImage: onlyFavorites ? "star" : "books.vertical",
                    description: Text(onlyFavorites ? "작품의 별 아이콘을 눌러 폴더를 지정해 즐겨찾기에 추가하세요." : "번역이 완료된 작품이 여기에 자동으로 저장됩니다.")
                )
            } else {
                List(items) { work in
                    HStack(spacing: 12) {
                        if let firstPage = work.pages.first,
                           let nsImg = NSImage(contentsOf: store.imageURL(for: work, page: firstPage)) {
                            Image(nsImage: nsImg)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 52, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        } else {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.secondary.opacity(0.15))
                                .frame(width: 52, height: 72)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(work.title).font(.headline)
                                Text(work.targetLanguage.code.uppercased())
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                                if work.isFavorite {
                                    Text(store.favoriteFolderName(for: work.favoriteFolderID))
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.yellow.opacity(0.2), in: Capsule())
                                }
                            }
                            Text("\(work.pages.count)쪽 · 북마크 \(work.bookmarks.count)개 · 마지막 읽음 \(work.lastReadPageIndex + 1)쪽")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !work.tags.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 4) {
                                        ForEach(work.tags, id: \.self) { tag in
                                            Button("#\(tag)") {
                                                selectedTagFilter = (selectedTagFilter == tag) ? nil : tag
                                            }
                                            .buttonStyle(.plain)
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(selectedTagFilter == tag ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                                            .foregroundStyle(selectedTagFilter == tag ? Color.white : Color.primary)
                                        }
                                    }
                                }
                            }
                            if let zip = work.outputZipPath {
                                Text(URL(fileURLWithPath: zip).lastPathComponent)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        Button {
                            tagPickerWorkID = work.id
                        } label: {
                            Image(systemName: work.tags.isEmpty ? "tag" : "tag.fill")
                                .foregroundStyle(work.tags.isEmpty ? Color.secondary : Color.accentColor)
                        }
                        .buttonStyle(.borderless)
                        .help("태그 추가 및 관리")
                        .popover(isPresented: Binding(
                            get: { tagPickerWorkID == work.id },
                            set: { if !$0 { tagPickerWorkID = nil } }
                        )) {
                            TagEditorPopover(workID: work.id) { tagPickerWorkID = nil }
                                .environmentObject(store)
                        }

                        Button {
                            favoritePickerWorkID = work.id
                        } label: {
                            Image(systemName: work.isFavorite ? "star.fill" : "star")
                                .foregroundStyle(work.isFavorite ? .yellow : .secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("즐겨찾기 및 폴더 지정")
                        .popover(isPresented: Binding(
                            get: { favoritePickerWorkID == work.id },
                            set: { if !$0 { favoritePickerWorkID = nil } }
                        )) {
                            FavoritePickerPopover(work: work) { favoritePickerWorkID = nil }
                                .environmentObject(store)
                        }

                        Menu("내보내기") {
                            ForEach(ExportFormat.allCases) { format in
                                Button(format.title) {
                                    if let exported = try? engine.exportWork(work, format: format) {
                                        NSWorkspace.shared.activateFileViewerSelecting([exported])
                                    }
                                }
                            }
                        }
                        .controlSize(.small)

                        Button("역식 편집") {
                            openWindow(id: "editor", value: EditorLaunch(workID: work.id, pageIndex: work.lastReadPageIndex))
                        }
                        .controlSize(.small)

                        Button("뷰어 열기") {
                            openWindow(id: "viewer", value: ViewerLaunch(workID: work.id, initialPage: work.lastReadPageIndex))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button(role: .destructive) {
                            store.deleteWork(id: work.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("작품 삭제")
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - 북마크 모음 화면

    private var bookmarksView: some View {
        let allRows: [(WorkItem, BookmarkItem)] = store.works.flatMap { work in
            work.bookmarks.map { (work, $0) }
        }
        let rows: [(WorkItem, BookmarkItem)] = {
            switch selectedBmFolder {
            case .all: return allRows
            case .uncategorized: return allRows.filter { $0.1.folderID == nil }
            case .folder(let id): return allRows.filter { $0.1.folderID == id }
            }
        }()

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        folderChip("전체 (\(allRows.count))", active: selectedBmFolder == .all) { selectedBmFolder = .all }
                        let uncatCount = allRows.filter { $0.1.folderID == nil }.count
                        folderChip("미분류 (\(uncatCount))", active: selectedBmFolder == .uncategorized) { selectedBmFolder = .uncategorized }
                        ForEach(store.bookmarkFolders) { folder in
                            let cnt = allRows.filter { $0.1.folderID == folder.id }.count
                            folderChip("\(folder.name) (\(cnt))", active: selectedBmFolder == .folder(folder.id)) {
                                selectedBmFolder = .folder(folder.id)
                            }
                            .contextMenu {
                                Button("폴더 삭제", role: .destructive) {
                                    if selectedBmFolder == .folder(folder.id) { selectedBmFolder = .all }
                                    store.deleteBookmarkFolder(id: folder.id)
                                }
                            }
                        }
                    }
                }

                HStack(spacing: 4) {
                    TextField("새 북마크 폴더", text: $newBmFolderName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                        .onSubmit { createBmFolder() }
                    Button("+") { createBmFolder() }
                        .controlSize(.small)
                        .disabled(newBmFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if rows.isEmpty {
                ContentUnavailableView("이 폴더에 저장된 북마크가 없습니다", systemImage: "bookmark", description: Text("뷰어 창에서 ⌘D 또는 북마크 버튼을 눌러 폴더를 지정해 페이지를 저장하세요."))
            } else {
                List(rows, id: \.1.id) { work, bookmark in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("\(work.title) — \(bookmark.pageIndex + 1)쪽")
                                    .font(.headline)
                                Text(store.bookmarkFolderName(for: bookmark.folderID))
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                            }
                            if !bookmark.note.isEmpty {
                                Text(bookmark.note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Menu("폴더 이동") {
                            Button("미분류") { store.moveBookmark(workID: work.id, bookmarkID: bookmark.id, to: nil) }
                            ForEach(store.bookmarkFolders) { folder in
                                Button(folder.name) { store.moveBookmark(workID: work.id, bookmarkID: bookmark.id, to: folder.id) }
                            }
                        }
                        .controlSize(.small)
                        Button("해당 쪽으로 열기") {
                            openWindow(id: "viewer", value: ViewerLaunch(workID: work.id, initialPage: bookmark.pageIndex))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button(role: .destructive) {
                            store.removeBookmark(workID: work.id, bookmarkID: bookmark.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
    }

    private func folderChip(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(active ? Color.accentColor : Color.secondary.opacity(0.14), in: Capsule())
                .foregroundStyle(active ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func createFavFolder() {
        if let created = store.addFavoriteFolder(name: newFavFolderName) {
            selectedFavFolder = .folder(created.id)
            newFavFolderName = ""
        }
    }

    private func createBmFolder() {
        if let created = store.addBookmarkFolder(name: newBmFolderName) {
            selectedBmFolder = .folder(created.id)
            newBmFolderName = ""
        }
    }

    // MARK: - Actions

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.zip, .png, .jpeg, .webP]
        if panel.runModal() == .OK {
            engine.enqueueFiles(panel.urls)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var collected: [URL] = []
        let group = DispatchGroup()
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        collected.append(url)
                    } else if let url = item as? URL {
                        collected.append(url)
                    }
                }
            }
        }
        group.notify(queue: .main) {
            if !collected.isEmpty { engine.enqueueFiles(collected) }
        }
        return !providers.isEmpty
    }
}
