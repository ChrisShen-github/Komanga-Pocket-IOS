import Foundation
import LocalAuthentication
import Observation

@MainActor
protocol PocketDeviceAuthentication: AnyObject {
    func verify(reason: String, completion: @escaping @MainActor @Sendable (Bool, LAError.Code?) -> Void)
    func invalidate()
}

private final class DeviceAuthentication: PocketDeviceAuthentication {
    private let context = LAContext()

    func verify(reason: String, completion: @escaping @MainActor @Sendable (Bool, LAError.Code?) -> Void) {
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            completion(false, (error as? LAError)?.code)
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
            let code = (error as? LAError)?.code
            Task { @MainActor in completion(success, code) }
        }
    }

    func invalidate() { context.invalidate() }
}

@Observable
@MainActor
final class PocketAppLock {
    static let preference = "pocket.privacy.appLock"
    private let defaults: UserDefaults
    private let makeAuthentication: () -> PocketDeviceAuthentication
    private var pending: PocketDeviceAuthentication?
    private var active = false
    private var autoPrompt = true
    private(set) var enabled: Bool
    private(set) var locked: Bool
    private(set) var message: String?

    var busy: Bool { pending != nil }
    var covered: Bool { enabled && (locked || !active) }

    init(defaults: UserDefaults = .standard,
         makeAuthentication: @escaping () -> PocketDeviceAuthentication = { DeviceAuthentication() }) {
        self.defaults = defaults
        self.makeAuthentication = makeAuthentication
        let preference = defaults.bool(forKey: Self.preference)
        enabled = preference
        locked = preference
    }

    func activate() {
        active = true
        if locked && autoPrompt { unlock() }
    }

    // System prompts and Control Center temporarily deactivate the scene.
    func deactivate() { active = false }

    func background() {
        active = false
        cancel()
        locked = enabled
        autoPrompt = true
        message = nil
    }

    func preferenceChanged(_ value: Bool) {
        guard enabled != value else { return }
        cancel()
        enabled = value
        locked = value
        message = nil
        autoPrompt = true
        if active && locked { unlock() }
    }

    func setEnabled(_ value: Bool) {
        guard !locked, value != enabled else { return }
        verify(reason: value ? "开启 Komanga Pocket 应用锁" : "关闭 Komanga Pocket 应用锁") {
            self.enabled = value
            self.defaults.set(value, forKey: Self.preference)
        }
    }

    func unlock() {
        guard locked else { return }
        verify(reason: "解锁 Komanga Pocket") { self.locked = false }
    }

    private func verify(reason: String, onSuccess: @escaping @MainActor () -> Void) {
        guard active, !busy else { return }
        autoPrompt = false
        message = nil
        let request = makeAuthentication()
        pending = request
        request.verify(reason: reason) { [weak self, weak request] success, code in
            guard let self, let request, self.pending === request else { return }
            self.pending = nil
            if success {
                onSuccess()
                return
            }
            switch code {
            case .passcodeNotSet:
                self.message = "请先在系统设置中设置设备密码。"
            case .userCancel, .systemCancel, .appCancel:
                break
            default:
                self.message = "未能验证身份，请重试。"
            }
        }
    }

    private func cancel() {
        let request = pending
        pending = nil
        request?.invalidate()
    }
}
