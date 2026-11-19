//
//  GoldLens.swift
//  GoldLens
//
//  Created by Arshia Moghbel on 7/12/26.
//

import SwiftUI
import UIKit

enum GoldLensQuickAction: String {
    case gold = "com.arshia.goldlens.gold"
    case dollar = "com.arshia.goldlens.dollar"
    case portfolio = "com.arshia.goldlens.portfolio"
}

extension Notification.Name {
    static let goldLensQuickAction = Notification.Name("goldLensQuickAction")
}

@MainActor
enum GoldLensQuickActions {
    private static var pendingAction: GoldLensQuickAction?

    static func configure(language: AppLanguage) {
        let persian = language == .persian
        UIApplication.shared.shortcutItems = [
            shortcut(.gold, title: persian ? "قیمت طلا" : "Gold price", icon: "circle.hexagongrid.fill"),
            shortcut(.dollar, title: persian ? "قیمت دلار" : "USD price", icon: "dollarsign.circle.fill"),
            shortcut(.portfolio, title: persian ? "دارایی من" : "Portfolio", icon: "wallet.pass.fill")
        ]
    }

    static func receive(_ item: UIApplicationShortcutItem) -> Bool {
        guard let action = GoldLensQuickAction(rawValue: item.type) else { return false }
        pendingAction = action
        NotificationCenter.default.post(name: .goldLensQuickAction, object: action)
        return true
    }

    static func consumePendingAction() -> GoldLensQuickAction? {
        defer { pendingAction = nil }
        return pendingAction
    }

    private static func shortcut(_ action: GoldLensQuickAction, title: String, icon: String) -> UIApplicationShortcutItem {
        UIApplicationShortcutItem(type: action.rawValue, localizedTitle: title, localizedSubtitle: nil, icon: UIApplicationShortcutIcon(systemImageName: icon))
    }
}

final class GoldLensAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        let language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "fa") ?? .persian
        GoldLensQuickActions.configure(language: language)
        return true
    }

    /// SwiftUI apps are scene based: Home Screen quick actions are delivered to the
    /// scene (not to `application(_:performActionFor:)`), so a scene delegate is attached here.
    func application(
        _: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        // Cold launch from a quick action.
        if let item = options.shortcutItem {
            _ = GoldLensQuickActions.receive(item)
        }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = GoldLensSceneDelegate.self
        return configuration
    }
}

final class GoldLensSceneDelegate: NSObject, UIWindowSceneDelegate {
    // App already running in the background.
    func windowScene(
        _: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(GoldLensQuickActions.receive(shortcutItem))
    }
}

@main
struct GoldLens: App {
    @UIApplicationDelegateAdaptor(GoldLensAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
