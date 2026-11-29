import Foundation
import LocalAuthentication

/// Optional Face ID lock (Settings → Require Face ID). Locks when the app goes to the background.
final class AppLock: ObservableObject {
    static let settingKey = "requireFaceID"

    @Published var isLocked: Bool

    init() {
        isLocked = UserDefaults.standard.bool(forKey: AppLock.settingKey)
    }

    func lockIfEnabled() {
        if UserDefaults.standard.bool(forKey: AppLock.settingKey) {
            isLocked = true
        }
    }

    func unlock() {
        guard isLocked else { return }
        let context = LAContext()
        var error: NSError?
        // Face ID, falling back to the phone passcode.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isLocked = false // no passcode set on the phone: nothing to check against
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Remote Desk") { ok, _ in
            DispatchQueue.main.async {
                if ok { self.isLocked = false }
            }
        }
    }
}
