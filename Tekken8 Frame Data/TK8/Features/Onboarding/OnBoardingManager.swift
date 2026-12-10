//
//  OnBoardingManager.swift
//  TK8
//

import Foundation
import UIKit

enum OnboardingManager {
    private static let shownVersionKey = "onboarding_shown_version"
    // Increment only when the announcement content changes, independently of app patch versions.
    private static let currentVersion = 4

    static func shouldShowOnboarding(defaults: UserDefaults = .standard) -> Bool {
        let shownVersion = defaults.integer(forKey: shownVersionKey)
        return shownVersion < currentVersion
    }

    static func hasCompletedOnboarding(defaults: UserDefaults = .standard) -> Bool {
        defaults.integer(forKey: shownVersionKey) > 0
    }

    static func markAsShown(defaults: UserDefaults = .standard) {
        let previousVersion = defaults.integer(forKey: shownVersionKey)
        defaults.set(max(previousVersion, currentVersion), forKey: shownVersionKey)
    }

    static func makeOnboardingVC(analytics: AnalyticsClient, defaults: UserDefaults = .standard) -> OnboardingViewController {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let isFirstLaunch = !hasCompletedOnboarding(defaults: defaults)
        let features: [OnboardingFeature]
        if isFirstLaunch {
            features = [
                OnboardingFeature(
                    icon: "list.bullet.rectangle",
                    iconColor: .tkRed,
                    title: "Frame Data".localized(),
                    description: "Tap a character to view the activation, guard, hit, and counter frames for all their moves.".localized()
                ),
                OnboardingFeature(
                    icon: "play.rectangle",
                    iconColor: .tkRed,
                    title: "Move videos".localized(),
                    description: "Tap a move with the play icon in the move list to see its details and watch how it works.".localized()
                ),
                OnboardingFeature(
                    icon: "note.text",
                    iconColor: .tkRed,
                    title: "MEMOS".localized(),
                    description: "You can create and edit notes for each character. Pin important notes to keep them at the top.".localized()
                ),
                OnboardingFeature(
                    icon: "icloud",
                    iconColor: .tkRed,
                    title: "TK8 Pro · iCloud memo sync".localized(),
                    description: "Automatically sync your memos across your Apple devices with TK8 Pro. Existing ad-free users get it automatically.".localized()
                )
            ]
        } else {
            features = [
                OnboardingFeature(
                    icon: "icloud",
                    iconColor: .tkRed,
                    title: "TK8 Pro · iCloud memo sync".localized(),
                    description: "Automatically sync your memos across your Apple devices with TK8 Pro. Existing ad-free users get it automatically.".localized()
                ),
                OnboardingFeature(
                    icon: "clock.arrow.circlepath",
                    iconColor: .tkRed,
                    title: "Automatic recovery points".localized(),
                    description: "Local snapshots are saved before major sync changes so you can preview and restore memos anytime in Settings.".localized()
                )
            ]
        }
        return OnboardingViewController(features: features, version: "v\(version)", isFirstLaunch: isFirstLaunch, analytics: analytics)
    }
}
