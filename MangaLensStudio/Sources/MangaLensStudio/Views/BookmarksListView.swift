import SwiftUI

struct BookmarksListView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.openWindow) private var openWindow

    @State private var selectedBmFolder: FolderFilter = .all
    @State private var newBmFolderName: String = ""

    var body: some View {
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

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        FolderChip(label: "전체 (\(allRows.count))", active: selectedBmFolder == .all) {
                            selectedBmFolder = .all
                        }
                        let uncatCount = allRows.filter { $0.1.folderID == nil }.count
                        FolderChip(label: "미분류 (\(uncatCount))", active: selectedBmFolder == .uncategorized) {
                            selectedBmFolder = .uncategorized
                        }
                        ForEach(store.bookmarkFolders) { folder in
                            let cnt = allRows.filter { $0.1.folderID == folder.id }.count
                            FolderChip(label: "\(folder.name) (\(cnt))", active: selectedBmFolder == .folder(folder.id)) {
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
            .background(.bar)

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

    private func createBmFolder() {
        if let created = store.addBookmarkFolder(name: newBmFolderName) {
            selectedBmFolder = .folder(created.id)
            newBmFolderName = ""
        }
    }
}
