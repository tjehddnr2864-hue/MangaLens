import AppKit
import CoreGraphics
import MangaCore
import SwiftUI

public struct EditorLaunch: Codable, Hashable, Sendable {
    public var workID: UUID
    public var pageIndex: Int

    public init(workID: UUID, pageIndex: Int = 0) {
        self.workID = workID
        self.pageIndex = pageIndex
    }
}

/// 비파괴 역식 편집기 창: 말풍선별 대사 수정, 글자 크기·글꼴·위치·색상 조정, 숨김/추가 및 재렌더링.
struct EditorWindow: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var engine: TranslationEngine
    let launch: EditorLaunch

    @State private var pageIndex: Int = 0
    @State private var originalCG: CGImage?
    @State private var previewImage: NSImage?
    @State private var items: [EditableBubble] = []
    @State private var selectedID: String?
    @State private var showBoxes: Bool = true
    @State private var showOriginal: Bool = false
    @State private var hasChanges: Bool = false
    @State private var statusText: String = ""

    private let fontOptions: [(name: String, label: String)] = [
        ("AppleSDGothicNeo-SemiBold", "산돌고딕 Neo SemiBold"),
        ("AppleSDGothicNeo-Bold", "산돌고딕 Neo Bold"),
        ("AppleSDGothicNeo-Medium", "산돌고딕 Neo Medium"),
        ("AppleSDGothicNeo-Heavy", "산돌고딕 Neo Heavy"),
        (".AppleSystemUIFontBold", "시스템 볼드"),
    ]

    private var work: WorkItem? {
        store.works.first { $0.id == launch.workID }
    }

    var body: some View {
        Group {
            if let work, !work.pages.isEmpty {
                VStack(spacing: 0) {
                    editorToolbar(work)
                    Divider()
                    HSplitView {
                        previewCanvas(work)
                            .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                        inspectorPanel(work)
                            .frame(minWidth: 300, idealWidth: 340, maxWidth: 400, maxHeight: .infinity)
                    }
                }
                .navigationTitle("역식 편집기 — \(work.title) (\(pageIndex + 1)/\(work.pages.count)쪽)")
                .onAppear {
                    pageIndex = max(0, min(work.pages.count - 1, launch.pageIndex))
                    loadPage(work: work, index: pageIndex)
                }
                .onChange(of: pageIndex) { _, newIdx in
                    loadPage(work: work, index: newIdx)
                }
            } else {
                ContentUnavailableView("편집할 작품이 없습니다", systemImage: "pencil.slash")
            }
        }
    }

    private func editorToolbar(_ work: WorkItem) -> some View {
        HStack(spacing: 10) {
            Button("이전 쪽") { pageIndex = max(0, pageIndex - 1) }
                .disabled(pageIndex <= 0)
                .controlSize(.small)
            Text("\(pageIndex + 1) / \(work.pages.count)쪽")
                .font(.caption)
                .monospacedDigit()
            Button("다음 쪽") { pageIndex = min(work.pages.count - 1, pageIndex + 1) }
                .disabled(pageIndex >= work.pages.count - 1)
                .controlSize(.small)

            Divider().frame(height: 18)

            Toggle("영역 표시", isOn: $showBoxes)
                .toggleStyle(.button)
                .controlSize(.small)
            Toggle("원본 보기", isOn: $showOriginal)
                .toggleStyle(.button)
                .controlSize(.small)

            Spacer()

            if !statusText.isEmpty {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Menu("다시 내보내기") {
                ForEach(ExportFormat.allCases) { format in
                    Button(format.title) {
                        if let url = try? engine.exportWork(work, format: format) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                            statusText = "\(format.title) 내보내기 완료"
                        }
                    }
                }
            }
            .controlSize(.small)

            Button("저장 및 적용") {
                saveAndRender(work: work)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func previewCanvas(_ work: WorkItem) -> some View {
        GeometryReader { geo in
            let displayImage: NSImage? = {
                if showOriginal, let orig = originalCG {
                    return NSImage(cgImage: orig, size: NSSize(width: orig.width, height: orig.height))
                }
                return previewImage
            }()

            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let img = displayImage {
                    let fitted = fitSize(imageSize: img.size, in: CGSize(width: geo.size.width - 24, height: geo.size.height - 24))
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: img)
                            .resizable()
                            .frame(width: fitted.width, height: fitted.height)

                        if showBoxes && !showOriginal {
                            ForEach(items) { item in
                                let isSelected = item.id == selectedID
                                let rect = CGRect(
                                    x: (item.textBox.x0 + item.offsetX) * fitted.width,
                                    y: (item.textBox.y0 + item.offsetY) * fitted.height,
                                    width: max(20, item.textBox.width * fitted.width),
                                    height: max(20, item.textBox.height * fitted.height)
                                )
                                ZStack(alignment: .topLeading) {
                                    Rectangle()
                                        .stroke(isSelected ? Color.accentColor : (item.isHidden ? Color.gray : Color.orange), lineWidth: isSelected ? 2.5 : 1.5)
                                        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                                    Text("#\(item.order)")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(isSelected ? Color.accentColor : Color.orange, in: RoundedRectangle(cornerRadius: 3))
                                        .foregroundStyle(.white)
                                }
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                                .onTapGesture {
                                    selectedID = item.id
                                }
                            }
                        }
                    }
                    .frame(width: fitted.width, height: fitted.height)
                } else {
                    Text("이미지를 불러오는 중…").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func inspectorPanel(_ work: WorkItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("말풍선 / 대사 목록 (\(items.count))")
                    .font(.headline)
                Spacer()
                Button("+ 대사 추가") {
                    addNewBubble()
                }
                .controlSize(.small)
            }
            .padding(12)

            List(items, selection: $selectedID) { item in
                HStack(spacing: 6) {
                    Text("#\(item.order)")
                        .font(.caption.bold())
                        .foregroundStyle(item.isHidden ? .secondary : Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.translatedText.isEmpty ? "(빈 대사)" : item.translatedText)
                            .font(.callout)
                            .lineLimit(1)
                            .strikethrough(item.isHidden)
                        if !item.originalText.isEmpty {
                            Text(item.originalText)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .tag(item.id)
            }
            .listStyle(.inset)
            .frame(height: 170)

            Divider()

            if let idx = items.firstIndex(where: { $0.id == selectedID }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("선택 영역 #\(items[idx].order)")
                                .font(.headline)
                            Spacer()
                            Toggle("숨기기", isOn: binding(idx, \.isHidden))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }

                        if !items[idx].originalText.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("원문").font(.caption).foregroundStyle(.secondary)
                                Text(items[idx].originalText)
                                    .font(.caption)
                                    .textSelection(.enabled)
                                    .padding(6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text("번역문").font(.caption).foregroundStyle(.secondary)
                            TextEditor(text: binding(idx, \.translatedText))
                                .font(.body)
                                .frame(height: 76)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                        }

                        Picker("글꼴", selection: binding(idx, \.fontName)) {
                            ForEach(fontOptions, id: \.name) { opt in
                                Text(opt.label).tag(opt.name)
                            }
                        }

                        Picker("글자색", selection: Binding(
                            get: { items[idx].forceDarkText },
                            set: { items[idx].forceDarkText = $0; rerenderPreview() }
                        )) {
                            Text("자동").tag(Bool?.none)
                            Text("검정").tag(Bool?.some(true))
                            Text("흰색").tag(Bool?.some(false))
                        }
                        .pickerStyle(.segmented)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("글자 크기 배율").font(.caption)
                                Spacer()
                                Text("\(Int(items[idx].fontScale * 100))%").font(.caption).monospacedDigit()
                            }
                            Slider(value: binding(idx, \.fontScale), in: 0.5...2.0, step: 0.05)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("위치 미세 조정").font(.caption)
                                Spacer()
                                Button("초기화") {
                                    items[idx].offsetX = 0
                                    items[idx].offsetY = 0
                                    rerenderPreview()
                                }
                                .controlSize(.mini)
                            }
                            HStack {
                                Text("X").font(.caption2)
                                Slider(value: binding(idx, \.offsetX), in: -0.15...0.15)
                            }
                            HStack {
                                Text("Y").font(.caption2)
                                Slider(value: binding(idx, \.offsetY), in: -0.15...0.15)
                            }
                        }

                        Button("이 대사 상자 삭제", role: .destructive) {
                            let removed = items[idx].id
                            items.remove(at: idx)
                            if selectedID == removed { selectedID = items.first?.id }
                            rerenderPreview()
                        }
                        .controlSize(.small)
                    }
                    .padding(12)
                }
            } else {
                Spacer()
                Text(items.isEmpty
                     ? "이 쪽에 저장된 레이어가 없습니다.\n‘+ 대사 추가’로 직접 식자하거나 새로 번역한 작품에서 편집하세요."
                     : "왼쪽 이미지 또는 위 목록에서 말풍선을 선택하세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding()
                Spacer()
            }
        }
    }

    private func binding<T>(_ index: Int, _ keyPath: WritableKeyPath<EditableBubble, T>) -> Binding<T> {
        Binding(
            get: { items[index][keyPath: keyPath] },
            set: { newValue in
                items[index][keyPath: keyPath] = newValue
                rerenderPreview()
            }
        )
    }

    private func loadPage(work: WorkItem, index: Int) {
        guard work.pages.indices.contains(index) else { return }
        let page = work.pages[index]
        let origURL = store.imageURL(for: work, page: page, original: true)
        originalCG = try? Raster.load(origURL)
        if let layer = store.loadLayer(for: work, pageIndex: index) {
            items = layer.items
        } else {
            items = []
        }
        selectedID = items.first?.id
        hasChanges = false
        statusText = ""
        if items.isEmpty {
            let transURL = store.imageURL(for: work, page: page, original: false)
            previewImage = NSImage(contentsOf: transURL)
        } else {
            rerenderPreview(markDirty: false)
        }
    }

    private func rerenderPreview(markDirty: Bool = true) {
        if markDirty { hasChanges = true }
        guard let orig = originalCG else { return }
        if let composed = try? PageComposer.compose(original: orig, items: items) {
            previewImage = NSImage(cgImage: composed, size: NSSize(width: composed.width, height: composed.height))
        }
    }

    private func saveAndRender(work: WorkItem) {
        guard work.pages.indices.contains(pageIndex), let orig = originalCG else { return }
        let page = work.pages[pageIndex]
        do {
            let layer = PageLayerData(pageIndex: pageIndex, width: orig.width, height: orig.height, items: items)
            try store.saveLayer(layer, for: work)
            let composed = try PageComposer.compose(original: orig, items: items)
            let dest = store.imageURL(for: work, page: page, original: false)
            try PageComposer.saveImage(composed, to: dest)
            previewImage = NSImage(cgImage: composed, size: NSSize(width: composed.width, height: composed.height))
            store.bumpRenderRevision()
            hasChanges = false
            statusText = "저장 및 재렌더링 완료"
        } catch {
            statusText = "저장 실패: \(error.localizedDescription)"
        }
    }

    private func addNewBubble() {
        let nextOrder = (items.map(\.order).max() ?? 0) + 1
        let bubble = EditableBubble(
            id: "manual-\(UUID().uuidString.prefix(6))",
            order: nextOrder,
            originalText: "",
            translatedText: "새 대사",
            textBox: Box(0.35, 0.42, 0.65, 0.56),
            erased: nil
        )
        items.append(bubble)
        selectedID = bubble.id
        rerenderPreview()
    }

    private func fitSize(imageSize: CGSize, in bounds: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }
}
