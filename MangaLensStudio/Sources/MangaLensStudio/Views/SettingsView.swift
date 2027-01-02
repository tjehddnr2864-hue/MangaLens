import AppKit
import SwiftUI

/// 설정 창: 통합 API 연결(cURL/Python/JS + Keychain 키), 2차/Vision 모델, 출력 폴더, 용어집 관리.
struct SettingsView: View {
    @EnvironmentObject private var store: LibraryStore

    @State private var codeInput: String = ""
    @State private var keyInput: String = ""
    @State private var parsedPreview: String = ""
    @State private var parsedResult: ParsedCodeResult?
    @State private var statusMessage: String = ""
    @State private var isConnecting: Bool = false
    @State private var newGlossaryName: String = ""
    @State private var newGlossaryText: String = ""

    private let apiClient = APIClient()

    var body: some View {
        TabView {
            apiConnectionTab
                .tabItem { Label("API 연결", systemImage: "key.fill") }

            optionsTab
                .tabItem { Label("번역 / 출력", systemImage: "slider.horizontal.3") }

            glossaryTab
                .tabItem { Label("용어집", systemImage: "character.book.closed") }
        }
        .frame(minWidth: 560, minHeight: 460)
    }

    private var apiConnectionTab: some View {
        Form {
            Section("연결된 API (\(store.providers.count))") {
                if store.providers.isEmpty {
                    Text("연결된 API가 없습니다. 아래에 요청 코드와 API 키를 붙여 넣어 연결하세요.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.providers) { provider in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.name).font(.callout.weight(.semibold))
                                Text("\(provider.route.displayName) · 기본 모델: \(provider.model) · 불러온 모델 \(store.catalogs[provider.id]?.count ?? 0)개")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("삭제", role: .destructive) {
                                try? KeychainStore.delete(provider.id)
                                store.removeProvider(id: provider.id)
                                statusMessage = "\(provider.name) 연결과 키를 삭제했습니다."
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            Section {
                TextEditor(text: $codeInput)
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(height: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.5))
                    .onChange(of: codeInput) { _, newValue in
                        updateParsedPreview(newValue)
                    }

                if !parsedPreview.isEmpty {
                    Text(parsedPreview)
                        .font(.caption)
                        .foregroundStyle(parsedResult == nil ? .red : .secondary)
                }

                HStack {
                    SecureField(parsedResult?.key != nil ? "코드에 적힌 키 사용 (덮어쓰려면 입력)" : "API 키 붙여넣기", text: $keyInput)
                        .textFieldStyle(.roundedBorder)
                    Button(isConnecting ? "연결 중…" : "연결하고 모델 불러오기") {
                        Task { await connectProvider() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(parsedResult == nil || isConnecting)
                }

                if !statusMessage.isEmpty {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("새 API 연결 (cURL · Python · JavaScript)")
            } footer: {
                Text("OpenAI, Claude, Gemini 호환 업체의 요청 코드를 그대로 붙여 넣으세요. 코드는 실행하지 않고 주소와 형식만 읽습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var optionsTab: some View {
        Form {
            Section("원문 및 폴백 / Vision 모델") {
                Picker("원문 언어", selection: Binding(
                    get: { store.settings.sourceLanguage },
                    set: { store.settings.sourceLanguage = $0; store.save() }
                )) {
                    ForEach(SourceLang.allCases) { lang in
                        Text(lang.title).tag(lang)
                    }
                }

                Picker("2차 번역 연결 (거절/실패 시)", selection: Binding(
                    get: { store.settings.fallbackProviderID },
                    set: { newID in
                        store.settings.fallbackProviderID = newID
                        store.settings.fallbackModelID = newID.isEmpty ? "none" : (store.provider(for: newID)?.model ?? "none")
                        store.save()
                    }
                )) {
                    Text("사용 안 함").tag("")
                    ForEach(store.providers) { p in
                        Text(p.name).tag(p.id)
                    }
                }

                if !store.settings.fallbackProviderID.isEmpty {
                    let fbModels = store.catalogs[store.settings.fallbackProviderID] ?? []
                    let fbSplit = CatalogModel.partitioned(fbModels)
                    Picker("2차 번역 모델", selection: Binding(
                        get: { store.settings.fallbackModelID },
                        set: { store.settings.fallbackModelID = $0; store.save() }
                    )) {
                        Text("원문 그대로 두기").tag("none")
                        if let def = store.provider(for: store.settings.fallbackProviderID)?.model, !def.isEmpty, !fbModels.contains(where: { $0.id == def }) {
                            Text(def).tag(def)
                        }
                        if !fbSplit.recommended.isEmpty {
                            Section("추천 모델") {
                                ForEach(fbSplit.recommended) { m in
                                    Text(m.displayLabel(in: fbModels)).tag(m.id)
                                }
                            }
                        }
                        if !fbSplit.others.isEmpty {
                            Section(fbSplit.recommended.isEmpty ? "모델" : "전체 모델") {
                                ForEach(fbSplit.others) { m in
                                    Text(m.displayLabel(in: fbModels)).tag(m.id)
                                }
                            }
                        }
                    }
                }

                Picker("Vision 연결 (하이브리드/클라우드)", selection: Binding(
                    get: { store.settings.visionProviderID },
                    set: { newID in
                        store.settings.visionProviderID = newID
                        store.settings.visionModelID = store.provider(for: newID)?.model ?? ""
                        store.save()
                    }
                )) {
                    Text("선택 안 함").tag("")
                    ForEach(store.providers) { p in
                        Text(p.name).tag(p.id)
                    }
                }
            }

            Section("성능 (병렬 코어 워커)") {
                Picker("동시 처리 코어 수", selection: Binding(
                    get: { store.settings.workerCores },
                    set: { store.settings.workerCores = $0; store.save() }
                )) {
                    Text("자동 (권장: \(StudioSettings.recommendedWorkerCores)개)").tag(0)
                    ForEach([1, 2, 3, 4, 6, 8], id: \.self) { count in
                        Text("\(count)개 동시 처리").tag(count)
                    }
                }
                let cpu = ProcessInfo.processInfo.activeProcessorCount
                let memGB = Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824).rounded())
                Text("현재 Mac: \(cpu)코어 / \(memGB)GB RAM. 각 워커는 독립된 ONNX 검출기와 Apple OCR 인스턴스를 사용해 여러 페이지를 동시에 번역·역식합니다. (워커 1개당 메모리 약 100~150MB 추가 사용)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("출력 형식 및 폴더") {
                Picker("기본 출력 형식", selection: Binding(
                    get: { store.settings.exportFormat },
                    set: { store.settings.exportFormat = $0; store.save() }
                )) {
                    ForEach(ExportFormat.allCases) { format in
                        Text(format.title).tag(format)
                    }
                }
                HStack {
                    Text(store.defaultOutputDirectory.path)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("폴더 선택…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        if panel.runModal() == .OK, let url = panel.url {
                            store.settings.outputDirectoryPath = url.path
                            store.save()
                        }
                    }
                    .controlSize(.small)
                }
            }

            Section("비용 관리") {
                HStack {
                    Text("하루 비용 상한 ($)")
                    Spacer()
                    TextField("0 = 제한 없음", value: Binding(
                        get: { store.settings.dailyUsdLimit },
                        set: { store.settings.dailyUsdLimit = max(0, $0); store.save() }
                    ), format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                }
                Text(String(format: "오늘 누적: $%.5f (단가 미확인 호출 %d회) · 0이면 상한 없음", store.dailySpend.usd, store.dailySpend.unknownCalls))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var glossaryTab: some View {
        Form {
            Section {
                HStack {
                    TextField("작품 이름", text: $newGlossaryName)
                        .textFieldStyle(.roundedBorder)
                    Button("추가") {
                        let name = newGlossaryName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let text = newGlossaryText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        let preset = GlossaryPreset(name: name, text: text)
                        store.upsertGlossary(preset)
                        store.settings.activeGlossaryID = preset.id
                        store.save()
                        newGlossaryName = ""
                        newGlossaryText = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(newGlossaryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                TextEditor(text: $newGlossaryText)
                    .font(.caption)
                    .frame(height: 75)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.5))
            } header: {
                Text("새 용어집 프리셋 추가")
            } footer: {
                Text("작품마다 캐릭터 이름과 말투 규칙을 저장해 두면 메인 화면 상단에서 바로 바꿔 쓸 수 있습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("저장된 용어집 (\(store.glossaries.count))") {
                if store.glossaries.isEmpty {
                    Text("저장된 용어집이 없습니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.glossaries) { preset in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name).font(.callout.weight(.semibold))
                                Text(preset.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Button("삭제", role: .destructive) {
                                store.removeGlossary(id: preset.id)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func updateParsedPreview(_ code: String) {
        parsedResult = nil
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            parsedPreview = ""
            return
        }
        do {
            let result = try CustomCodeParser.parse(code)
            parsedResult = result
            var parts = ["전송 대상: \(result.spec.name)", result.spec.route.displayName]
            if !result.spec.model.isEmpty { parts.append("모델: \(result.spec.model)") }
            if result.key != nil { parts.append("코드 내 키 감지됨") }
            parsedPreview = parts.joined(separator: " · ")
        } catch {
            parsedPreview = error.localizedDescription
        }
    }

    private func connectProvider() async {
        guard let parsed = parsedResult else { return }
        let apiKey = keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (parsed.key ?? "") : keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            statusMessage = "API 키를 입력해 주세요."
            return
        }
        isConnecting = true
        defer { isConnecting = false }

        do {
            var spec = parsed.spec
            var models: [CatalogModel] = []
            do {
                models = try await apiClient.listModels(provider: spec, apiKey: apiKey)
            } catch let err as APIError where err.action != .key && [400, 404, 405, 501].contains(err.status) {
                models = []
            }
            if spec.model.isEmpty, let first = models.first {
                spec.model = first.id
            }
            guard !spec.model.isEmpty else {
                statusMessage = "모델 이름을 찾지 못했습니다. model 값이 적힌 코드를 붙여 넣어 주세요."
                return
            }
            try KeychainStore.save(apiKey, for: spec.id)
            store.upsertProvider(spec, models: models)
            codeInput = ""
            keyInput = ""
            parsedPreview = ""
            parsedResult = nil
            statusMessage = "\(spec.name) 연결 완료 (모델 \(models.count)개 불러옴, 기본 모델: \(spec.model))"
        } catch {
            statusMessage = "연결 실패: \(error.localizedDescription)"
        }
    }
}
