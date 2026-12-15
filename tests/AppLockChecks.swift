import Foundation
import LocalAuthentication

@MainActor
private final class AuthenticationStub: PocketDeviceAuthentication {
    var invalidated = false
    var method: PocketVerification?
    var reply: (@MainActor @Sendable (Bool, LAError.Code?) -> Void)?

    func verify(_ method: PocketVerification, reason: String,
                completion: @escaping @MainActor @Sendable (Bool, LAError.Code?) -> Void) {
        precondition(!reason.isEmpty)
        self.method = method
        reply = completion
    }

    func invalidate() { invalidated = true }
}

@main
struct AppLockChecks {
    @MainActor
    static func main() {
        let suite = "AppLockChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var requests: [AuthenticationStub] = []
        func makeLock() -> PocketAppLock {
            PocketAppLock(defaults: defaults) {
                let request = AuthenticationStub()
                requests.append(request)
                return request
            }
        }

        let lock = makeLock()
        lock.activate()
        precondition(!lock.enabled && !lock.covered && requests.isEmpty)
        lock.setEnabled(true)
        requests.last!.reply!(false, .passcodeNotSet)
        precondition(!lock.enabled && lock.message != nil)
        lock.setEnabled(true)
        lock.setEnabled(true)
        precondition(requests.count == 2 && !lock.enabled)
        lock.deactivate()
        requests.last!.reply!(true, nil)
        lock.activate()
        precondition(lock.enabled && !lock.covered && !lock.busy)
        lock.deactivate()
        precondition(lock.covered && !lock.locked)
        lock.activate()
        precondition(!lock.covered && requests.count == 2)

        let launch = makeLock()
        precondition(launch.locked && launch.covered)
        launch.activate()
        precondition(requests.last!.method == .biometrics)
        launch.deactivate()
        requests.last!.reply!(false, .userCancel)
        precondition(requests.count == 3 && launch.covered)
        launch.activate()
        precondition(requests.count == 4 && requests.last!.method == .passcode && launch.locked)
        requests.last!.reply!(false, .userCancel)
        launch.deactivate()
        launch.activate()
        precondition(requests.count == 4 && launch.covered && !launch.busy)
        for error: LAError.Code in [.userFallback, .authenticationFailed, .biometryLockout,
                                    .biometryNotEnrolled, .biometryNotAvailable] {
            launch.unlock()
            let biometric = requests.last!
            biometric.reply!(false, error)
            precondition(requests.last!.method == .passcode && launch.covered)
            biometric.reply!(true, nil)
            precondition(launch.locked)
            requests.last!.reply!(false, .userCancel)
            precondition(launch.covered && !launch.busy)
        }
        launch.unlock(using: .passcode)
        precondition(requests.last!.method == .passcode)
        requests.last!.reply!(false, .authenticationFailed)
        precondition(launch.covered && launch.message != nil)
        launch.unlock(using: .passcode)
        requests.last!.reply!(true, nil)
        precondition(!launch.covered)
        launch.background()
        launch.activate()
        requests.last!.reply!(false, .systemCancel)
        precondition(launch.covered && !launch.busy)
        launch.unlock()
        launch.deactivate()
        requests.last!.reply!(false, .userCancel)
        launch.background()
        launch.activate()
        precondition(requests.last!.method == .biometrics)
        requests.last!.reply!(false, .userCancel)
        precondition(requests.last!.method == .passcode)
        let stale = requests.last!
        launch.unlock()
        precondition(requests.last === stale)
        launch.background()
        launch.activate()
        stale.reply!(true, nil)
        precondition(stale.invalidated && launch.busy && launch.locked)
        requests.last!.reply!(true, nil)
        precondition(!launch.covered && !launch.locked)

        launch.setEnabled(false)
        precondition(requests.last!.method == .owner)
        requests.last!.reply!(false, .userCancel)
        precondition(launch.enabled && makeLock().locked && !launch.busy)
        launch.setEnabled(false)
        let abortedDisable = requests.last!
        launch.background()
        abortedDisable.reply!(true, nil)
        precondition(launch.enabled && launch.covered)
        launch.activate()
        requests.last!.reply!(true, nil)
        launch.setEnabled(false)
        requests.last!.reply!(true, nil)
        precondition(!makeLock().enabled && !launch.covered)
        launch.background()
        launch.activate()
        precondition(!launch.covered && !launch.busy)
        print("PASS App Lock settings, relaunch, privacy, cancellation, background and stale replies")
    }
}
