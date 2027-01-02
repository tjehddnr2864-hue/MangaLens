import AppKit
import SwiftUI

struct LibraryGridView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var engine: TranslationEngine
    @Environment(\.openWindow) private var openWindow

    let onlyFavorites: Bool

    @State private var librarySearch: String = ""
    @State private var favoritePickerWorkID: UUID?
    @State private var tagPickerWorkID: UUID?
    @State private var selectedTagFilter: String? = nil
    @State private var selectedFavFolder: FolderFilter = .all
    @State private var newFavFolderName: String = ""

    var body: some View {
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

        VStack(spacing: 0) {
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
                            FolderChip(label: "전체 (\(baseItems.count))", active: selectedFavFolder == .all) {
                                selectedFavFolder = .all
                            }
                            let uncatCount = baseItems.filter { $0.favoriteFolderID == nil }.count
                            FolderChip(label: "미분류 (\(uncatCount))", active: selectedFavFolder == .uncategorized) {
                                selectedFavFolder = .uncategorized
                            }
                            ForEach(store.favoriteFolders) { folder in
                                let cnt = baseItems.filter { $0.favoriteFolderID == folder.id }.count
                                FolderChip(label: "\(folder.name) (\(cnt))", active: selectedFavFolder == .folder(folder.id)) {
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
            .background(.bar)

            Divider()

            if items.isEmpty {
                ContentUnavailableView(
                    onlyFavorites ? "이 폴더에 즐겨찾기한 작품이 없습니다" : "번역 완료된 작품이 없습니다",
                    systemImage: onlyFavorites ? "star" : "books.vertical",
                    description: Text(onlyFavorites ? "작품의 별 아이콘을 눌러 폴더를 지정해 즐겨찾기에 추가하세요." : "번역이 완료된 작품이 여기에 자동으로 저장됩니다.")
                )
            } else {
                List(items) { work in
                    workRow(work)
                }
                .listStyle(.inset)
            }
        }
    }

    private func workRow(_ work: WorkItem) -> some View {
        HStack(spacing: 12) {
            if let firstPage = work.pages.first,
               let nsImg = NSImage(contentsOf: store.imageURL(for: work, page: firstPage)) {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 54, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                    .frame(width: 54, height: 76)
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

    private func createFavFolder() {
        if let created = store.addFavoriteFolder(name: newFavFolderName) {
            selectedFavFolder = .folder(created.id)
            newFavFolderName = ""
        }
    }
}
