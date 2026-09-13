//
//  Notices.swift
//  DiskBop
//

import Foundation
import UserNotifications
import DiskBopCore

/// The one notification DiskBop sends.
///
/// Off until asked for, and permission is requested at that moment rather than
/// at launch — an app that asks to notify you before it has anything to say is
/// asking on spec. One notice when a disk enters "filling fast", and at most
/// one per disk per day however often it crosses back and forth.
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

    static func fillingFast(
        disk name: String,
        identity: VolumeIdentity,
        weather: Weather,
        grower: String?
    ) {
        let content = UNMutableNotificationContent()
        content.title = "\(name) is filling fast"
        var body = weather.roomPhrase
            .map { "\($0.prefix(1).capitalized + $0.dropFirst()) of room at this week's rate." }
            ?? "It is running out of room."
        if let grower { body += " Most of it: \(grower)." }
        content.body = body
        content.sound = nil
        content.userInfo = [diskKey: identity.rawValue]

        let request = UNNotificationRequest(
            identifier: "filling-fast-\(name)-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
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
