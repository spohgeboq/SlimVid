import AppKit
import Foundation
import SlimVidCore
import UserNotifications

@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    private var hasRequestedAuthorization = false

    private var canUseUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func configure() {
        guard canUseUserNotifications else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorizationIfNeeded() {
        guard canUseUserNotifications, !hasRequestedAuthorization else { return }
        hasRequestedAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notifyBatchFinished(
        completedCount: Int,
        failedCount: Int,
        totalOriginalBytes: Int64,
        totalCompressedBytes: Int64,
        singleFileName: String?
    ) {
        guard canUseUserNotifications, completedCount > 0 else { return }

        let content = UNMutableNotificationContent()
        content.sound = .default

        let fromStr = SlimVidFormatters.fileSize(totalOriginalBytes)
        let toStr = SlimVidFormatters.fileSize(totalCompressedBytes)
        let savedBytes = max(0, totalOriginalBytes - totalCompressedBytes)
        let pct: Int = {
            guard totalOriginalBytes > 0 else { return 0 }
            let ratio = Double(totalOriginalBytes - totalCompressedBytes) / Double(totalOriginalBytes)
            return Int((ratio * 100.0).rounded())
        }()
        let changeStr = pct > 0 ? "−\(pct)%" : (pct < 0 ? "+\(abs(pct))%" : "0%")

        if completedCount == 1, failedCount == 0, let name = singleFileName {
            content.title = "Сжатие завершено"
            content.subtitle = name
            content.body = "\(fromStr) → \(toStr) (\(changeStr))"
        } else {
            content.title = failedCount > 0
                ? "Очередь завершена (\(completedCount) готово, \(failedCount) с ошибкой)"
                : "Сжато видео: \(completedCount)"
            if savedBytes > 0 {
                let savedStr = SlimVidFormatters.fileSize(savedBytes)
                content.body = "\(fromStr) → \(toStr) (\(changeStr)), сэкономлено \(savedStr)"
            } else {
                content.body = "\(fromStr) → \(toStr) (\(changeStr))"
            }
        }

        let request = UNNotificationRequest(
            identifier: "slimvid.batch.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
        }
        completionHandler()
    }
}
