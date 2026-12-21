import AppKit
import SlimVidCore
import SwiftUI

struct JobRowView: View {
    let job: VideoJob
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onRemove: () -> Void
    let onRevealInFinder: (URL) -> Void
    let onCopyFile: (URL) -> Void
    let onCompareImage: ((ImageCompareItem) -> Void)?

    @ViewState private var isHovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            thumbnailView

            VStack(alignment: .leading, spacing: 4) {
                headerLine
                metadataLine
                statusSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actionsCluster
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private var borderColor: Color {
        switch job.state {
        case .failed:
            return Color.red.opacity(0.35)
        case .completed, .completedImage:
            return Color.primary.opacity(isHovering ? 0.14 : 0.08)
        default:
            return Color.primary.opacity(isHovering ? 0.15 : 0.08)
        }
    }

    private var isCompleted: Bool {
        switch job.state {
        case .completed, .completedImage: return true
        default: return false
        }
    }

    private var thumbnailView: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image = job.thumbnail {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Color.primary.opacity(0.06)
                        Image(systemName: job.isImage ? "photo" : "film")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 68, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
            )

            if isCompleted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white, .green)
                    .offset(x: 4, y: 4)
            }
        }
    }

    private var headerLine: some View {
        HStack(spacing: 6) {
            Text(job.fileName)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(job.inputURL.path(percentEncoded: false))

            Text(job.shortBadge)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(job.isImage ? Color.purple : Color.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(job.isImage ? Color.purple.opacity(0.12) : Color.primary.opacity(0.06))
                )
        }
    }

    @ViewBuilder
    private var metadataLine: some View {
        if let meta = job.metadata {
            Text(meta.summaryLine)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        } else if let imgMeta = job.imageMetadata {
            Text(imgMeta.summaryLine)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        } else {
            Text(job.inputURL.pathExtension.uppercased())
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        switch job.state {
        case .queued:
            HStack(spacing: 6) {
                Image(systemName: "clock")
                    .font(.system(size: 10))
                Text("В очереди…")
                    .font(.system(size: 11))
            }
            .foregroundStyle(.secondary)
            .padding(.top, 2)

        case .probing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("Чтение метаданных…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)

        case .processingImage(let update):
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: update.fraction, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(.purple)

                Text(update.statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.top, 2)

        case .compressing(let update):
            VStack(alignment: .leading, spacing: 3) {
                if job.metadata?.durationSeconds != nil {
                    ProgressView(value: update.fraction, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }

                HStack(spacing: 6) {
                    if update.isFinalizing {
                        Text("99% · Финализация \(job.preset.outputExtension.uppercased())…")
                            .foregroundStyle(.secondary)
                    } else if job.metadata?.durationSeconds != nil {
                        let percent = Int((update.fraction * 100.0).rounded())
                        Text("\(percent)%")
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)

                        if let eta = update.etaSeconds {
                            Text("· осталось \(SlimVidFormatters.eta(eta))")
                                .foregroundStyle(.secondary)
                        }

                        if let speed = update.speed, speed > 0.05 {
                            Text(String(format: "· %.1f×", speed))
                                .foregroundStyle(.tertiary)
                        }
                    } else {
                        Text("Обработано \(SlimVidFormatters.duration(update.outTimeSeconds))")
                            .foregroundStyle(.secondary)
                        if let speed = update.speed, speed > 0.05 {
                            Text(String(format: "· %.1f×", speed))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .font(.system(size: 11))
                .monospacedDigit()
            }
            .padding(.top, 2)

        case .completedImage(let result):
            HStack(spacing: 6) {
                Text(result.formattedHeadline)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)

                Text(result.formattedChangeBadge)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(result.badgeIsPositive ? Color.green : Color.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(result.badgeIsPositive ? Color.green.opacity(0.14) : Color.orange.opacity(0.14))
                    )

                if job.autoCopied {
                    Label("В буфере ⌘V", systemImage: "checkmark")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                }
            }
            .padding(.top, 2)

        case .completed(let result):
            HStack(spacing: 6) {
                let fromStr = SlimVidFormatters.fileSize(result.originalSizeBytes)
                let toStr = SlimVidFormatters.fileSize(result.compressedSizeBytes)
                Text("\(fromStr) → \(toStr)")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)

                let pct = result.reductionPercentage
                Text(result.formattedChangeBadge)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(pct > 0 ? Color.green : (pct < 0 ? Color.orange : Color.secondary))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(pct > 0 ? Color.green.opacity(0.14) : (pct < 0 ? Color.orange.opacity(0.14) : Color.primary.opacity(0.06)))
                    )

                if job.autoCopied {
                    Label("В буфере ⌘V", systemImage: "checkmark")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                }

                if result.originalTrashed {
                    Label("Оригинал в Корзине", systemImage: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let warn = result.trashWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .help(warn)
                }
            }
            .padding(.top, 2)

        case .cancelled:
            Text("Отменено")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.top, 2)

        case .failed(let message):
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .padding(.top, 1)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .help(message)
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var actionsCluster: some View {
        switch job.state {
        case .queued, .probing, .compressing, .processingImage:
            Button(action: onCancel) {
                Label("Отменить", systemImage: "xmark")
                    .labelStyle(.titleOnly)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Отменить обработку этого файла")

        case .completedImage(let result):
            HStack(spacing: 6) {
                if let onCompareImage,
                   FileManager.default.fileExists(atPath: job.inputURL.path(percentEncoded: false)) {
                    Button {
                        onCompareImage(
                            ImageCompareItem(
                                id: job.id,
                                title: job.fileName,
                                originalURL: job.inputURL,
                                result: result
                            )
                        )
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                                .font(.system(size: 11, weight: .medium))
                            Text("До/После")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Сравнить оригинал и результат ползунком")
                }

                Button {
                    onCopyFile(result.outputURL)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: job.justCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                        Text(job.justCopied ? "Скопировано" : "Копировать")
                    }
                    .foregroundStyle(job.justCopied ? .green : .primary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    onRevealInFinder(result.outputURL)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 11, weight: .medium))
                        Text("Finder")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                removeIconButton
            }

        case .completed(let result):
            HStack(spacing: 6) {
                Button {
                    onCopyFile(result.outputURL)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: job.justCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                        Text(job.justCopied ? "Скопировано" : "Копировать")
                    }
                    .foregroundStyle(job.justCopied ? .green : .primary)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Скопировать готовый файл в буфер обмена (Cmd+V в Telegram, Notion, браузер)")

                Button {
                    onRevealInFinder(result.outputURL)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 11, weight: .medium))
                        Text("В Finder")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Показать готовый файл в Finder")

                removeIconButton
            }

        case .cancelled, .failed:
            HStack(spacing: 6) {
                Button(action: onRetry) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                        Text("Повторить")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                removeIconButton
            }
        }
    }

    private var removeIconButton: some View {
        Button(action: onRemove) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isHovering ? 1.0 : 0.45)
        .help("Убрать из списка")
    }
}
