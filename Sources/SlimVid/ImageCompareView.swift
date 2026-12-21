import AppKit
import SlimVidCore
import SwiftUI

struct ImageCompareItem: Identifiable {
    let id: UUID
    let title: String
    let originalURL: URL
    let result: ImageProcessResult
}

struct ImageCompareView: View {
    let item: ImageCompareItem
    let onCopy: (URL) -> Void
    let onRevealInFinder: (URL) -> Void
    let onClose: () -> Void

    @ViewState private var splitRatio: CGFloat = 0.5
    @ViewState private var beforeImage: NSImage?
    @ViewState private var afterImage: NSImage?
    @ViewState private var justCopied = false
    @ViewState private var isZoomed = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            ZStack {
                CheckerboardBackdrop()

                if let beforeImage, let afterImage {
                    if isZoomed {
                        ScrollView([.horizontal, .vertical]) {
                            compareCanvas(before: beforeImage, after: afterImage)
                                .frame(
                                    width: max(640, min(1800, afterImage.size.width)),
                                    height: max(420, min(1200, afterImage.size.height))
                                )
                                .padding(16)
                        }
                    } else {
                        compareCanvas(before: beforeImage, after: afterImage)
                            .padding(16)
                    }
                } else {
                    ProgressView("Загрузка превью…")
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footer
        }
        .frame(minWidth: 680, idealWidth: 780, minHeight: 520, idealHeight: 600)
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            let origURL = item.originalURL
            let outURL = item.result.outputURL
            let loaded: (NSImage?, NSImage?) = await Task.detached(priority: .userInitiated) {
                let b = (try? ImageInspector.loadOrientedCGImage(from: origURL))
                    .map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
                    ?? NSImage(contentsOf: origURL)
                let a = (try? ImageInspector.loadOrientedCGImage(from: outURL))
                    .map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
                    ?? NSImage(contentsOf: outURL)
                return (b, a)
            }.value
            self.beforeImage = loaded.0
            self.afterImage = loaded.1
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.result.outputURL.lastPathComponent)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    Text(item.result.formattedHeadline)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    Text(item.result.formattedChangeBadge)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.green.opacity(0.15)))
                }
            }

            Spacer()

            Button(isZoomed ? "2× (вкл)" : "1×") {
                isZoomed.toggle()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Переключить масштаб просмотра")

            Button("Готово") {
                onClose()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(.bar)
    }

    private func compareCanvas(before: NSImage, after: NSImage) -> some View {
        let aspect = after.size.height > 0 ? (after.size.width / after.size.height) : 1.0
        return GeometryReader { geo in
            let fitted = fittedSize(in: geo.size, aspect: aspect)
            let w = fitted.width
            let h = fitted.height
            let splitX = w * splitRatio

            ZStack {
                ZStack {
                    Image(nsImage: after)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: w, height: h)

                    Image(nsImage: before)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: w, height: h)
                        .mask(
                            HStack(spacing: 0) {
                                Rectangle().frame(width: max(0, splitX))
                                Spacer(minLength: 0)
                            }
                            .frame(width: w, height: h)
                        )

                    // Vertical divider line + circular handle
                    Rectangle()
                        .fill(Color.white.opacity(0.95))
                        .frame(width: 2, height: h)
                        .shadow(color: .black.opacity(0.45), radius: 3)
                        .position(x: splitX, y: h / 2)

                    Circle()
                        .fill(Color.white)
                        .frame(width: 28, height: 28)
                        .shadow(color: .black.opacity(0.32), radius: 5, y: 1)
                        .overlay(
                            Image(systemName: "arrow.left.and.right")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.black)
                        )
                        .position(x: splitX, y: h / 2)

                    // Corner tags
                    HStack {
                        tagPill("До · \(item.result.originalDimensionsText)")
                        Spacer()
                        tagPill("После · \(item.result.outputDimensionsText)")
                    }
                    .padding(10)
                    .frame(width: w, height: h, alignment: .top)
                }
                .frame(width: w, height: h)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            let ratio = val.location.x / max(1, w)
                            splitRatio = min(1.0, max(0.0, ratio))
                        }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func tagPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.black.opacity(0.62)))
    }

    private func fittedSize(in container: CGSize, aspect: CGFloat) -> CGSize {
        guard container.width > 1, container.height > 1, aspect > 0 else {
            return CGSize(width: 300, height: 200)
        }
        let containerAspect = container.width / container.height
        if aspect > containerAspect {
            return CGSize(width: container.width, height: container.width / aspect)
        } else {
            return CGSize(width: container.height * aspect, height: container.height)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text("До")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            Slider(value: $splitRatio, in: 0...1)
                .frame(maxWidth: 260)

            Text("После")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                onCopy(item.result.outputURL)
                justCopied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.8))
                    justCopied = false
                }
            } label: {
                Label(justCopied ? "Скопировано" : "Копировать (⌘V)", systemImage: justCopied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(justCopied ? .green : .primary)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                onRevealInFinder(item.result.outputURL)
            } label: {
                Label("В Finder", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

private struct CheckerboardBackdrop: View {
    var body: some View {
        Canvas { ctx, size in
            let tile: CGFloat = 12
            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            let light = Color.primary.opacity(0.04)
            let dark = Color.primary.opacity(0.09)
            for r in 0..<rows {
                for c in 0..<cols {
                    let rect = CGRect(x: CGFloat(c) * tile, y: CGFloat(r) * tile, width: tile, height: tile)
                    ctx.fill(Path(rect), with: .color((r + c).isMultiple(of: 2) ? light : dark))
                }
            }
        }
    }
}
