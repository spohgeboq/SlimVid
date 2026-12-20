import AppKit
import Foundation
import SlimVidCore
import SwiftUI

public struct FloatingPillPayload: Sendable {
    public let headline: String
    public let badgeText: String?
    public let badgeIsPositive: Bool
    public let subtitle: String
    public let copiedToClipboard: Bool
    public let fileURLs: [URL]

    public init(
        headline: String,
        badgeText: String?,
        badgeIsPositive: Bool = true,
        subtitle: String,
        copiedToClipboard: Bool,
        fileURLs: [URL]
    ) {
        self.headline = headline
        self.badgeText = badgeText
        self.badgeIsPositive = badgeIsPositive
        self.subtitle = subtitle
        self.copiedToClipboard = copiedToClipboard
        self.fileURLs = fileURLs
    }
}

/// Non-activating macOS Floating HUD Pill (like Clop / Shottr) that glides smoothly into the corner
/// of the screen right after compression or download without stealing focus from Telegram / Chrome / Notion.
@MainActor
public final class FloatingPillHUD {
    public static let shared = FloatingPillHUD()

    private var panel: FloatingHUDPanel?
    private var dismissTask: Task<Void, Never>?
    private var isHovered = false
    private let displayDuration: TimeInterval = 4.6

    private init() {}

    public func show(_ payload: FloatingPillPayload) {
        dismissTask?.cancel()
        dismissTask = nil

        let iconImage = Self.loadAppIcon()
        let contentView = FloatingPillView(
            payload: payload,
            iconImage: iconImage,
            onRevealInFinder: { [weak self] in
                if !payload.fileURLs.isEmpty {
                    NSWorkspace.shared.activateFileViewerSelecting(payload.fileURLs)
                }
                self?.dismiss()
            },
            onClose: { [weak self] in
                self?.dismiss()
            },
            onHoverChange: { [weak self] hovering in
                self?.setHovering(hovering)
            }
        )

        let hosting = NSHostingController(rootView: contentView)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

        let fittingSize = hosting.view.fittingSize
        let pillWidth = max(310, min(420, fittingSize.width))
        let pillHeight = max(64, fittingSize.height)

        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let marginRight: CGFloat = 18
        let marginTop: CGFloat = 16
        let finalOrigin = NSPoint(
            x: visibleFrame.maxX - pillWidth - marginRight,
            y: visibleFrame.maxY - pillHeight - marginTop
        )
        let startOrigin = NSPoint(x: finalOrigin.x + 28, y: finalOrigin.y)

        if let existing = panel {
            existing.contentViewController = hosting
            existing.setFrame(NSRect(origin: finalOrigin, size: NSSize(width: pillWidth, height: pillHeight)), display: true)
            existing.alphaValue = 1.0
            existing.orderFrontRegardless()
        } else {
            let newPanel = FloatingHUDPanel(
                contentRect: NSRect(origin: startOrigin, size: NSSize(width: pillWidth, height: pillHeight)),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = true
            newPanel.level = .floating
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            newPanel.isMovableByWindowBackground = false
            newPanel.hidesOnDeactivate = false
            newPanel.ignoresMouseEvents = false
            newPanel.contentViewController = hosting
            newPanel.alphaValue = 0.0
            newPanel.orderFrontRegardless()

            self.panel = newPanel

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.26
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                newPanel.animator().alphaValue = 1.0
                newPanel.animator().setFrame(
                    NSRect(origin: finalOrigin, size: NSSize(width: pillWidth, height: pillHeight)),
                    display: true
                )
            }
        }

        scheduleAutoDismiss()
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        guard let currentPanel = panel else { return }
        self.panel = nil

        let exitFrame = NSRect(
            x: currentPanel.frame.origin.x + 20,
            y: currentPanel.frame.origin.y,
            width: currentPanel.frame.width,
            height: currentPanel.frame.height
        )

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            currentPanel.animator().alphaValue = 0.0
            currentPanel.animator().setFrame(exitFrame, display: true)
        }, completionHandler: {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    currentPanel.orderOut(nil)
                }
            }
        })
    }

    private func setHovering(_ hovering: Bool) {
        isHovered = hovering
        if hovering {
            dismissTask?.cancel()
            dismissTask = nil
        } else {
            scheduleAutoDismiss(delay: 2.0)
        }
    }

    private func scheduleAutoDismiss(delay: TimeInterval? = nil) {
        dismissTask?.cancel()
        guard !isHovered else { return }
        let waitSeconds = delay ?? displayDuration
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(waitSeconds))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private static func loadAppIcon() -> NSImage? {
        // Works both inside SlimVid.app AND when invoked from background SlimVidBridge!
        let bundleIcon = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/AppIcon.icns")
        if let img = NSImage(contentsOf: bundleIcon) {
            return img
        }
        let installedIcon = URL(fileURLWithPath: "/Applications/SlimVid.app/Contents/Resources/AppIcon.icns")
        if let img = NSImage(contentsOf: installedIcon) {
            return img
        }
        return NSApp?.applicationIconImage
    }
}

private final class FloatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct FloatingPillView: View {
    let payload: FloatingPillPayload
    let iconImage: NSImage?
    let onRevealInFinder: () -> Void
    let onClose: () -> Void
    let onHoverChange: (Bool) -> Void

    var body: some View {
        HStack(spacing: 11) {
            ZStack(alignment: .bottomTrailing) {
                if let iconImage {
                    Image(nsImage: iconImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 40, height: 40)
                } else {
                    Image(systemName: "film.fill")
                        .font(.system(size: 20))
                        .frame(width: 40, height: 40)
                }

                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white, .green)
                    .offset(x: 2, y: 2)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(payload.headline)
                        .font(.system(size: 13.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let badge = payload.badgeText, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 11, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(payload.badgeIsPositive ? Color.green : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(payload.badgeIsPositive ? Color.green.opacity(0.16) : Color.primary.opacity(0.08))
                            )
                    }
                }

                HStack(spacing: 5) {
                    if payload.copiedToClipboard {
                        Text("✓ В буфере ⌘V")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.green)
                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    Text(payload.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                if !payload.fileURLs.isEmpty {
                    Button(action: onRevealInFinder) {
                        Image(systemName: "folder")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Показать в Finder")
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Закрыть")
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(minWidth: 320, maxWidth: 410)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .onHover { hovering in
            onHoverChange(hovering)
        }
    }
}
