import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TranslateWorkspaceView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var engine: TranslationEngine
    @Environment(\.openWindow) private var openWindow

    @State private var isDropTargeted: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 10) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 34))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary)
                Text("이미지(PNG · JPG · WEBP) 또는 ZIP 파일을 여기로 드래그하세요")
                    .font(.headline)
                Text("여러 ZIP 파일을 올리면 각 ZIP별로 번역 후 <원본이름>_\(store.settings.targetLanguage.code).zip 으로 자동 재압축됩니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("이미지 / ZIP 파일 선택…") { pickFiles() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isDropTargeted ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.2, dash: [6]))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.32))
            )
            .animation(.easeInOut(duration: 0.15), value: isDropTargeted)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers)
            }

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
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let elapsed = job.elapsedSeconds {
                    Text(String(format: "%.1f초", elapsed))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let eta = job.etaSeconds {
                    Text(String(format: "남은 약 %.0f초", eta))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.blue)
                }
                if job.inputTokens > 0 || job.outputTokens > 0 {
                    Text("토큰: 입력 \(job.inputTokens) / 출력 \(job.outputTokens)\(job.reasoningTokens > 0 ? " / 추론 \(job.reasoningTokens)" : "")")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if job.estimatedUsd > 0 {
                    Text(String(format: "예상 $%.4f", job.estimatedUsd))
                        .font(.caption.monospacedDigit())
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
        let lock = NSLock()
        var collected: [URL] = []
        let group = DispatchGroup()
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    let resolved: URL?
                    if let data = item as? Data {
                        resolved = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        resolved = item as? URL
                    }
                    if let resolved {
                        lock.withLock { collected.append(resolved) }
                    }
                }
            }
        }
        group.notify(queue: .main) {
            let urls = lock.withLock { collected }
            if !urls.isEmpty { engine.enqueueFiles(urls) }
        }
        return !providers.isEmpty
    }
}
