//
//  Notices.swift
//  DiskBop
//

import Foundation
import UserNotifications
import DiskBopCore

/// Delivery is separate from the decision to notify. No file names or
/// project paths are included in a disk alert shown on the lock screen.
struct SpaceNotice: Equatable, Sendable {
    enum Reason: Equatable, Sendable { case lowSpace, fillingFast }

    let reason: Reason
    let disk: String
    let identity: VolumeIdentity
    let body: String

    var title: String {
        switch reason {
        case .lowSpace: "\(disk) is low on space"
        case .fillingFast: "\(disk) is filling fast"
        }
    }
}

enum Notices {

    static let quietPeriod: TimeInterval = 86_400

    /// Asked for only when the switch is turned on. Returns whether it was
    /// granted, so the switch can go back if it was not.
    static func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert]) { granted, _ in
                    continuation.resume(returning: granted)
                }
        }
    }

    /// Which disk a notification was about, so tapping it opens that disk.
    static let diskKey = "diskbop.disk"

    static func post(_ notice: SpaceNotice) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = nil
        content.userInfo = [diskKey: notice.identity.rawValue]
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "space-\(notice.identity.rawValue)", content: content, trigger: nil
        ))
    }

    /// Said once, when a folder crosses the line its owner drew. It states the
    /// figure and suggests nothing: an allowance is a number someone asked to
    /// be told about, not a verdict on their files.
    static func overAllowance(
        disk name: String,
        identity: VolumeIdentity,
        reading: Allowances.Reading
    ) {
        let content = UNMutableNotificationContent()
        content.title = "\(reading.name) is over its allowance"
        content.body = "On \(name): \(Allowances.phrase(reading))."
        content.sound = nil
        content.userInfo = [diskKey: identity.rawValue]

        let request = UNNotificationRequest(
            identifier: "allowance-\(name)-\(reading.path)-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
