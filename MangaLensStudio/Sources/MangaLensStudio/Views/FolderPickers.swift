import SwiftUI

/// 즐겨찾기 등록/수정 시 넣을 폴더를 지정하거나 새 폴더를 바로 만드는 팝오버.
struct FavoritePickerPopover: View {
    @EnvironmentObject private var store: LibraryStore
    let work: WorkItem
    var onDismiss: () -> Void

    @State private var selectedFolderID: UUID?
    @State private var newFolderName: String = ""

    init(work: WorkItem, onDismiss: @escaping () -> Void) {
        self.work = work
        self.onDismiss = onDismiss
        _selectedFolderID = State(initialValue: work.favoriteFolderID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(work.isFavorite ? "즐겨찾기 폴더 변경" : "즐겨찾기 추가")
                .font(.headline)

            Picker("폴더 선택", selection: $selectedFolderID) {
                Text("미분류").tag(UUID?.none)
                ForEach(store.favoriteFolders) { folder in
                    Text(folder.name).tag(UUID?.some(folder.id))
                }
            }
            .pickerStyle(.menu)

            HStack(spacing: 6) {
                TextField("새 폴더 이름", text: $newFolderName)
                    .textFieldStyle(.roundedBorder)
                Button("만들기") {
                    if let created = store.addFavoriteFolder(name: newFolderName) {
                        selectedFolderID = created.id
                        newFolderName = ""
                    }
                }
                .controlSize(.small)
                .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Divider()

            HStack {
                if work.isFavorite {
                    Button("즐겨찾기 해제", role: .destructive) {
                        store.setFavorite(workID: work.id, isFavorite: false, folderID: nil)
                        onDismiss()
                    }
                    .controlSize(.small)
                }
                Spacer()
                Button("취소") { onDismiss() }
                    .controlSize(.small)
                Button("저장") {
                    store.setFavorite(workID: work.id, isFavorite: true, folderID: selectedFolderID)
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}

/// 페이지 북마크 등록/수정 시 넣을 폴더와 메모를 지정하는 팝오버.
struct BookmarkPickerPopover: View {
    @EnvironmentObject private var store: LibraryStore
    let work: WorkItem
    let pageIndex: Int
    var onDismiss: () -> Void

    @State private var selectedFolderID: UUID?
    @State private var note: String = ""
    @State private var newFolderName: String = ""

    private var existing: BookmarkItem? {
        work.bookmarks.first { $0.pageIndex == pageIndex }
    }

    init(work: WorkItem, pageIndex: Int, onDismiss: @escaping () -> Void) {
        self.work = work
        self.pageIndex = pageIndex
        self.onDismiss = onDismiss
        let found = work.bookmarks.first { $0.pageIndex == pageIndex }
        _selectedFolderID = State(initialValue: found?.folderID)
        _note = State(initialValue: found?.note ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(existing != nil ? "\(pageIndex + 1)쪽 북마크 수정" : "\(pageIndex + 1)쪽 북마크 추가")
                .font(.headline)

            Picker("폴더 선택", selection: $selectedFolderID) {
                Text("미분류").tag(UUID?.none)
                ForEach(store.bookmarkFolders) { folder in
                    Text(folder.name).tag(UUID?.some(folder.id))
                }
            }
            .pickerStyle(.menu)

            HStack(spacing: 6) {
                TextField("새 폴더 이름", text: $newFolderName)
                    .textFieldStyle(.roundedBorder)
                Button("만들기") {
                    if let created = store.addBookmarkFolder(name: newFolderName) {
                        selectedFolderID = created.id
                        newFolderName = ""
                    }
                }
                .controlSize(.small)
                .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            TextField("메모 (선택)", text: $note)
                .textFieldStyle(.roundedBorder)

            Divider()

            HStack {
                if let existing {
                    Button("삭제", role: .destructive) {
                        store.removeBookmark(workID: work.id, bookmarkID: existing.id)
                        onDismiss()
                    }
                    .controlSize(.small)
                }
                Spacer()
                Button("취소") { onDismiss() }
                    .controlSize(.small)
                Button("저장") {
                    store.saveBookmark(
                        workID: work.id,
                        pageIndex: pageIndex,
                        note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                        folderID: selectedFolderID
                    )
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 290)
    }
}
