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

/// Non-activating macOS Floating HUD Pill (like native macOS notifications / Clop).
/// - Never steals focus from Telegram / Chrome / Finder.
/// - Auto-dismisses unconditionally after 5 seconds.
/// - Supports smooth swipe-right to dismiss via BOTH two-finger trackpad scroll AND click-and-drag, plus `×`.
@MainActor
public final class FloatingPillHUD {
    public static let shared = FloatingPillHUD()

    private var panel: FloatingHUDPanel?
    private var dismissTimer: Timer?
    private var baseOrigin: NSPoint = .zero
    private var swipeOffsetX: CGFloat = 0
    private var swipeSnapBackTimer: Timer?
    private var isDismissing = false
    private let displayDuration: TimeInterval = 5.0

    private init() {}

    public func show(_ payload: FloatingPillPayload) {
        cancelTimers()
        isDismissing = false
        swipeOffsetX = 0

        let iconImage = Self.loadAppIcon()
        let contentView = FloatingPillView(
            payload: payload,
            iconImage: iconImage,
            onRevealInFinder: { [weak self] in
                if !payload.fileURLs.isEmpty {
                    NSWorkspace.shared.activateFileViewerSelecting(payload.fileURLs)
                }
                self?.dismiss(animated: true)
            },
            onClose: { [weak self] in
                self?.dismiss(animated: true)
            }
        )

        let hosting = FirstMouseHostingView(rootView: contentView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor

        let fittingSize = hosting.fittingSize
        let pillWidth = max(316, min(420, ceil(fittingSize.width)))
        let pillHeight = max(64, ceil(fittingSize.height))
        let pillSize = NSSize(width: pillWidth, height: pillHeight)
        hosting.frame = NSRect(origin: .zero, size: pillSize)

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
        let startOrigin = NSPoint(x: finalOrigin.x + 36, y: finalOrigin.y)
        self.baseOrigin = finalOrigin

        if let existing = panel {
            existing.contentView = hosting
            existing.setFrame(NSRect(origin: finalOrigin, size: pillSize), display: true)
            existing.alphaValue = 1.0
            existing.orderFrontRegardless()
        } else {
            let newPanel = FloatingHUDPanel(
                contentRect: NSRect(origin: startOrigin, size: pillSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = true
            newPanel.level = .floating
            newPanel.isFloatingPanel = true
            newPanel.becomesKeyOnlyIfNeeded = true
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            newPanel.isMovableByWindowBackground = false
            newPanel.hidesOnDeactivate = false
            newPanel.ignoresMouseEvents = false
            newPanel.isReleasedWhenClosed = false
            newPanel.onSwipeDelta = { [weak self] deltaX in
                self?.handleHorizontalSwipeDelta(deltaX)
            }
            newPanel.onSwipeEnded = { [weak self] in
                self?.handleHorizontalSwipeEnded()
            }
            newPanel.contentView = hosting
            newPanel.alphaValue = 0.0
            newPanel.orderFrontRegardless()

            self.panel = newPanel

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.24
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                newPanel.animator().alphaValue = 1.0
                newPanel.animator().setFrame(NSRect(origin: finalOrigin, size: pillSize), display: true)
            }
        }

        scheduleAutoDismiss(after: displayDuration)
    }

    public func dismiss(animated: Bool = true) {
        cancelTimers()
        guard let currentPanel = panel else { return }
        self.panel = nil
        self.isDismissing = true
        self.swipeOffsetX = 0

        guard animated else {
            currentPanel.orderOut(nil)
            currentPanel.close()
            self.isDismissing = false
            return
        }

        let currentFrame = currentPanel.frame
        let exitFrame = NSRect(
            x: max(currentFrame.origin.x, baseOrigin.x) + 96,
            y: currentFrame.origin.y,
            width: currentFrame.width,
            height: currentFrame.height
        )

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.20
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            currentPanel.animator().alphaValue = 0.0
            currentPanel.animator().setFrame(exitFrame, display: true)
        }, completionHandler: {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    currentPanel.orderOut(nil)
                    currentPanel.close()
                }
            }
        })

        // Hard safety teardown: guarantee the panel is NEVER left stuck even if animation callback doesn't fire.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            MainActor.assumeIsolated {
                currentPanel.orderOut(nil)
                currentPanel.close()
            }
        }
    }

    // MARK: - Swipe-Right Gesture Handling

    private func handleHorizontalSwipeDelta(_ deltaRight: CGFloat) {
        guard !isDismissing, let currentPanel = panel else { return }

        swipeSnapBackTimer?.invalidate()
        swipeSnapBackTimer = nil

        swipeOffsetX = max(0, swipeOffsetX + deltaRight)
        let origin = NSPoint(x: baseOrigin.x + swipeOffsetX, y: baseOrigin.y)
        currentPanel.setFrameOrigin(origin)
        currentPanel.alphaValue = max(0.12, 1.0 - (swipeOffsetX / 150.0))

        if swipeOffsetX >= 72 {
            dismiss(animated: true)
            return
        }

        // If momentum scroll events stop without an explicit `.ended` phase, snap back or dismiss shortly after.
        let snapTimer = Timer(timeInterval: 0.16, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleHorizontalSwipeEnded()
            }
        }
        RunLoop.main.add(snapTimer, forMode: .common)
        swipeSnapBackTimer = snapTimer
    }

    private func handleHorizontalSwipeEnded() {
        swipeSnapBackTimer?.invalidate()
        swipeSnapBackTimer = nil

        guard !isDismissing, let currentPanel = panel else { return }
        if swipeOffsetX >= 36 {
            dismiss(animated: true)
            return
        }

        swipeOffsetX = 0
        let targetFrame = NSRect(origin: baseOrigin, size: currentPanel.frame.size)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            currentPanel.animator().alphaValue = 1.0
            currentPanel.animator().setFrame(targetFrame, display: true)
        }
    }

    // MARK: - Timers

    private func scheduleAutoDismiss(after seconds: TimeInterval) {
        dismissTimer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dismiss(animated: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dismissTimer = timer
    }

    private func cancelTimers() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        swipeSnapBackTimer?.invalidate()
        swipeSnapBackTimer = nil
    }

    private static func loadAppIcon() -> NSImage? {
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

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// Non-activating panel that intercepts BOTH two-finger trackpad swipes right (`scrollWheel`)
/// AND click-and-drag right (`leftMouseDragged`) anywhere on the pill, while forwarding normal
/// clicks directly to the Finder and Close buttons.
private final class FloatingHUDPanel: NSPanel {
    var onSwipeDelta: ((CGFloat) -> Void)?
    var onSwipeEnded: (() -> Void)?

    private var dragStartScreenX: CGFloat?
    private var lastDragScreenX: CGFloat?
    private var isDraggingHorizontally = false

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .scrollWheel:
            if event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended {
                onSwipeEnded?()
                return
            }
            let rawX = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : (event.scrollingDeltaX * 14.0)
            let rightDelta = event.isDirectionInvertedFromDevice ? rawX : -rawX
            if abs(rightDelta) > 0.25 {
                onSwipeDelta?(rightDelta)
                return
            }
            super.sendEvent(event)

        case .leftMouseDown:
            dragStartScreenX = NSEvent.mouseLocation.x
            lastDragScreenX = dragStartScreenX
            isDraggingHorizontally = false
            super.sendEvent(event)

        case .leftMouseDragged:
            let currentX = NSEvent.mouseLocation.x
            if dragStartScreenX == nil {
                dragStartScreenX = currentX
                lastDragScreenX = currentX
            }
            let startX = dragStartScreenX ?? currentX
            let prevX = lastDragScreenX ?? currentX
            lastDragScreenX = currentX

            if !isDraggingHorizontally && abs(currentX - startX) >= 8 {
                isDraggingHorizontally = true
            }
            if isDraggingHorizontally {
                onSwipeDelta?(currentX - prevX)
                return
            }
            super.sendEvent(event)

        case .leftMouseUp:
            let wasDragging = isDraggingHorizontally
            dragStartScreenX = nil
            lastDragScreenX = nil
            isDraggingHorizontally = false
            if wasDragging {
                onSwipeEnded?()
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }
}

private struct FloatingPillView: View {
    let payload: FloatingPillPayload
    let iconImage: NSImage?
    let onRevealInFinder: () -> Void
    let onClose: () -> Void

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
                .help("Закрыть (или смахните вправо)")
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
    }
}
