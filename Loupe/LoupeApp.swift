import SwiftUI

@main
struct LoupeApp: App {
    init() {
        #if DEBUG
        // UI tests start from an empty library with default options.
        if ProcessInfo.processInfo.arguments.contains("-uiTesting") {
            let fm = FileManager.default
            for u in (try? fm.contentsOfDirectory(at: ScanStore.root, includingPropertiesForKeys: nil)) ?? [] {
                try? fm.removeItem(at: u)
            }
            try? fm.removeItem(at: SignatureStore.dir)
            for k in ["flashMode", "edgeMode", "customPapers"] { UserDefaults.standard.removeObject(forKey: k) }
            UIView.setAnimationsEnabled(false)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
