import Foundation
import LocalAuthentication

@MainActor
private final class AuthenticationStub: PocketDeviceAuthentication {
    var invalidated = false
    var reply: (@MainActor @Sendable (Bool, LAError.Code?) -> Void)?

    func verify(reason: String, completion: @escaping @MainActor @Sendable (Bool, LAError.Code?) -> Void) {
        precondition(!reason.isEmpty)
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
        launch.deactivate()
        requests.last!.reply!(false, .userCancel)
        launch.activate()
        precondition(requests.count == 3 && launch.covered && !launch.busy)
        launch.unlock()
        requests.last!.reply!(false, .authenticationFailed)
        precondition(launch.covered && launch.message != nil)
        launch.unlock()
        let stale = requests.last!
        launch.background()
        launch.activate()
        stale.reply!(true, nil)
        precondition(stale.invalidated && launch.busy && launch.locked)
        requests.last!.reply!(true, nil)
        precondition(!launch.covered && !launch.locked)

        launch.setEnabled(false)
        requests.last!.reply!(false, .userCancel)
        precondition(launch.enabled && makeLock().locked)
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
