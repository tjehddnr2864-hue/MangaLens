import SwiftUI

/// 작품 태그 편집 팝오버: 내장 한/영 태그 + 사용자 커스텀 태그 실시간 자동완성 및 직접 입력 지원.
struct TagEditorPopover: View {
    @EnvironmentObject private var store: LibraryStore
    let workID: UUID
    var onDismiss: () -> Void

    @State private var input: String = ""

    private var work: WorkItem? {
        store.works.first { $0.id == workID }
    }

    var body: some View {
        Group {
            if let work {
                let suggestions = store.tagSuggestions(matching: input, for: work)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("태그 관리 — \(work.title)")
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                        Button("완료") { onDismiss() }
                            .controlSize(.small)
                    }

                    // 현재 등록된 태그
                    if work.tags.isEmpty {
                        Text("등록된 태그가 없습니다. 아래에서 태그를 검색하거나 직접 입력하세요.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(work.tags, id: \.self) { tag in
                                    HStack(spacing: 4) {
                                        Text("#\(tag)").font(.caption)
                                        Button {
                                            store.removeTag(tag, from: work.id)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.caption2)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.16), in: Capsule())
                                }
                            }
                        }
                    }

                    // 태그 입력 & 직접 추가
                    HStack(spacing: 6) {
                        TextField("태그 검색 또는 직접 입력 (예: 판타지, fantasy)", text: $input)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { addTypedTag(work: work) }
                        Button("추가") { addTypedTag(work: work) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    // 자동완성 목록
                    Text(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "추천 태그" : "자동완성 (\(suggestions.count))")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if suggestions.isEmpty {
                        Text("일치하는 내장 태그가 없습니다. Enter 또는 ‘추가’를 눌러 커스텀 태그로 등록하세요.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        List(suggestions) { item in
                            Button {
                                store.addTag(item.value, to: work.id)
                                input = ""
                            } label: {
                                HStack {
                                    Text("#\(item.value)")
                                        .font(.callout)
                                    if let alias = item.alias {
                                        Text(alias)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(item.category)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.14), in: Capsule())
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .listStyle(.inset)
                        .frame(height: 190)
                    }
                }
                .padding(14)
                .frame(width: 340)
            }
        }
    }

    private func addTypedTag(work: WorkItem) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.addTag(trimmed, to: work.id)
        input = ""
    }
}
