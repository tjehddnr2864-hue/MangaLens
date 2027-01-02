import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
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

enum FolderFilter: Hashable {
    case all
    case uncategorized
    case folder(UUID)
}

struct FolderChip: View {
    let label: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.caption.weight(active ? .semibold : .regular))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(active ? Color.accentColor : Color.primary.opacity(0.06), in: Capsule())
                .overlay(Capsule().strokeBorder(active ? Color.clear : Color.primary.opacity(0.08), lineWidth: 0.5))
                .foregroundStyle(active ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

struct MainView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var engine: TranslationEngine
    @Environment(\.openSettings) private var openSettings

    @State private var selection: SidebarSection = .translate

    private func badgeCount(for section: SidebarSection) -> Int {
        switch section {
        case .translate: engine.jobs.filter { $0.status == .running || $0.status == .queued }.count
        case .library: store.works.count
        case .favorites: store.works.filter(\.isFavorite).count
        case .bookmarks: store.works.reduce(0) { $0 + $1.bookmarks.count }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(SidebarSection.allCases, selection: $selection) { section in
                Label(section.rawValue, systemImage: section.icon)
                    .symbolRenderingMode(.hierarchical)
                    .badge(badgeCount(for: section))
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 205)
        } detail: {
            VStack(spacing: 0) {
                topControlBar
                Divider()
                Group {
                    switch selection {
                    case .translate: TranslateWorkspaceView()
                    case .library: LibraryGridView(onlyFavorites: false)
                    case .favorites: LibraryGridView(onlyFavorites: true)
                    case .bookmarks: BookmarksListView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - 메인 상단 모델 / OCR / 언어 선택 바

    private var topControlBar: some View {
        HStack(spacing: 12) {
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
                Label("\(store.settings.effectiveWorkerCores)코어", systemImage: "cpu")
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .foregroundStyle(.secondary)
                if store.dailySpend.usd > 0 || store.dailySpend.unknownCalls > 0 {
                    Text(store.dailySpend.usd > 0 ? String(format: "오늘 $%.4f", store.dailySpend.usd) : "오늘 \(store.dailySpend.unknownCalls)호출")
                        .font(.caption2.monospacedDigit())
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
        .background(.ultraThinMaterial)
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
}
