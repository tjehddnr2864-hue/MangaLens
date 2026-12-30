import SwiftUI

public struct ViewerLaunch: Codable, Hashable, Sendable {
    public var workID: UUID
    public var initialPage: Int?

    public init(workID: UUID, initialPage: Int? = nil) {
        self.workID = workID
        self.initialPage = initialPage
    }
}

@main
struct MangaLensStudioApp: App {
    @StateObject private var store: LibraryStore
    @StateObject private var engine: TranslationEngine

    init() {
        let store = LibraryStore()
        _store = StateObject(wrappedValue: store)
        _engine = StateObject(wrappedValue: TranslationEngine(store: store))
    }

    var body: some Scene {
        WindowGroup("MangaLens Studio") {
            MainView()
                .environmentObject(store)
                .environmentObject(engine)
                .frame(minWidth: 960, minHeight: 640)
        }
        .defaultSize(width: 1140, height: 740)

        WindowGroup("작품 뷰어", id: "viewer", for: ViewerLaunch.self) { $launch in
            if let launch {
                ViewerWindow(launch: launch)
                    .environmentObject(store)
                    .frame(minWidth: 760, minHeight: 560)
            } else {
                Text("열 작품이 지정되지 않았습니다.")
                    .frame(minWidth: 400, minHeight: 300)
            }
        }
        .defaultSize(width: 1080, height: 820)

        WindowGroup("역식 편집기", id: "editor", for: EditorLaunch.self) { $launch in
            if let launch {
                EditorWindow(launch: launch)
                    .environmentObject(store)
                    .environmentObject(engine)
                    .frame(minWidth: 880, minHeight: 620)
            } else {
                Text("편집할 작품이 지정되지 않았습니다.")
                    .frame(minWidth: 400, minHeight: 300)
            }
        }
        .defaultSize(width: 1120, height: 780)

        Settings {
            SettingsView()
                .environmentObject(store)
                .frame(width: 620, height: 560)
        }
    }
}
