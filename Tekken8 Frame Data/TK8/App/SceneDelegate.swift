//
//  SceneDelegate.swift
//  Tekken8 Frame Data
//
//  Created by 문영균 on 1/21/25.
//

import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let container = DIContainer()
    private let versionManager: VersionManageable
    
    override init() {
        versionManager = container.makeVersionManager()
        
        super.init()
    }
     
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = (scene as? UIWindowScene) else { return }
        
        let window = UIWindow(windowScene: windowScene)
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-testMemoAutosaveFailure") {
            window.rootViewController = UINavigationController(rootViewController: container.makeMemoAutosaveUITestViewController())
            self.window = window
            window.makeKeyAndVisible()
            return
        }
        #endif

        container.appearance.register(window)
        
        Task {
            do {
                try await versionManager.checkFrameDataVersion()
            } catch {
                NSLog(error.localizedDescription)
            }
        }

        window.rootViewController = UINavigationController(rootViewController: container.makeCharacterListViewController())
        container.startCloudSyncIfNeeded()

        self.window = window
        window.makeKeyAndVisible()
    }
}
