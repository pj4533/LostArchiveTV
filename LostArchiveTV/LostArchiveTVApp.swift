//
//  LostArchiveTVApp.swift
//  LostArchiveTV
//
//  Created by PJ Gray on 4/19/25.
//

import SwiftUI
import OSLog
import Mixpanel

@main
struct LostArchiveTVApp: App {
    // Track app state changes
    @Environment(\.scenePhase) private var scenePhase
    
    init() {
        // The unit tests run inside this app: stay idle so they are not disturbed
        guard !AppRuntime.isRunningTests else { return }
        
        #if DEBUG
        MemoryMap.startLoggingIfAsked()
        #if arch(arm64)
        MainThreadSampler.startIfAsked()
        #endif
        #endif

        Task.detached(priority: .utility) {
            TrimmedVideoFile.removeLeftovers()
        }
        
        // Before anything can be changed: it has to be told what the user deletes
        _ = ICloudSync.shared
        
        // Initialize environment service to load API keys
        let environmentService = EnvironmentService.shared
        
        // Initialize Mixpanel with token from environment
        if !environmentService.mixpanelToken.isEmpty {
            Mixpanel.initialize(token: environmentService.mixpanelToken)
        } else {
            Logger.network.error("Mixpanel token not found - analytics will not be tracked")
        }
        
        // Generate and persist anonymous user ID
        let userDefaults = UserDefaults.standard
        let anonymousUserIDKey = "anonymousUserID"
        
        if let existingID = userDefaults.string(forKey: anonymousUserIDKey) {
            // Use existing ID
            Mixpanel.mainInstance().identify(distinctId: existingID)
        } else {
            // Generate new UUID for this installation
            let newID = UUID().uuidString
            userDefaults.set(newID, forKey: anonymousUserIDKey)
            Mixpanel.mainInstance().identify(distinctId: newID)
        }
        
        Mixpanel.mainInstance().track(event: "App Launch")
    }
    
    var body: some Scene {
        WindowGroup {
            if AppRuntime.isRunningTests {
                EmptyView()
            } else {
                ContentView()
            }
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            Self.tell(.shared, about: newPhase)
            if newPhase == .active {
                ICloudSync.shared?.sceneIsActive()
            } else if oldPhase == .active {
                ICloudSync.shared?.sceneIsLeaving()
            }
            switch newPhase {
            case .active:
                Logger.network.info("App became active")
            case .inactive:
                Logger.network.info("App became inactive")
            case .background:
                // Cancel all network tasks when app moves to background
                Logger.network.info("App moved to background - cancelling all URLSession tasks")
                cancelAllNetworkTasks()
            @unknown default:
                Logger.network.info("Unknown scene phase change")
            }
        }
    }
    
    /// The system takes the ports from an app that it suspends, without telling it. So the films close theirs when the user leaves,
    /// and open them again on return. Not while the app is only inactive: behind Control Centre the video plays on.
    static func tell(_ films: FilmSessions, about phase: ScenePhase) {
        switch phase {
        case .active: Task { await films.resume() }
        case .background: films.suspend()
        case .inactive: break
        @unknown default: break
        }
    }

    // Helper function to cancel all network tasks
    private func cancelAllNetworkTasks() {
        // Cancel all tasks in the shared session
        URLSession.shared.getAllTasks { tasks in
            for task in tasks {
                task.cancel()
                Logger.network.debug("Cancelled URLSession task: \(task)")
            }
            Logger.network.info("Cancelled \(tasks.count) shared URLSession tasks")
        }
    }
}
