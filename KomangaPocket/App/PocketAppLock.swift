import Foundation
import LocalAuthentication
import Observation
import Security

enum PocketVerification {
    case owner, biometrics, passcode
}

@MainActor
protocol PocketDeviceAuthentication: AnyObject {
    func verify(_ method: PocketVerification, reason: String,
                completion: @escaping @MainActor @Sendable (Bool, LAError.Code?) -> Void)
    func invalidate()
}

private final class DeviceAuthentication: PocketDeviceAuthentication {
    private let context = LAContext()

    func verify(_ method: PocketVerification, reason: String,
                completion: @escaping @MainActor @Sendable (Bool, LAError.Code?) -> Void) {
        var error: NSError?
        let policy: LAPolicy = method == .biometrics ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
        guard context.canEvaluatePolicy(policy, error: &error) else {
            completion(false, (error as? LAError)?.code)
            return
        }
        let reply: @Sendable (Bool, Error?) -> Void = { success, error in
            let code = (error as? LAError)?.code
            Task { @MainActor in completion(success, code) }
        }
        // With no usable biometrics, the owner policy already prompts for the
        // device passcode. Only override it when it could restart Face ID.
        if method == .passcode && context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) {
            guard let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .devicePasscode, nil
            ) else {
                completion(false, nil)
                return
            }
            context.evaluateAccessControl(access, operation: .useItem, localizedReason: reason, reply: reply)
        } else {
            if method == .biometrics {
                context.localizedCancelTitle = "使用设备密码"
                context.localizedFallbackTitle = ""
            }
            context.evaluatePolicy(policy, localizedReason: reason, reply: reply)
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
    private var nextPrompt: PocketVerification? = .biometrics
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
        if locked, let nextPrompt { unlock(using: nextPrompt) }
    }

    // System prompts and Control Center temporarily deactivate the scene.
    func deactivate() { active = false }

    func background() {
        active = false
        cancel()
        locked = enabled
        nextPrompt = .biometrics
        message = nil
    }

    func preferenceChanged(_ value: Bool) {
        guard enabled != value else { return }
        cancel()
        enabled = value
        locked = value
        message = nil
        nextPrompt = .biometrics
        if active && locked { unlock() }
    }

    func setEnabled(_ value: Bool) {
        guard !locked, value != enabled else { return }
        verify(.owner, reason: value ? "开启 Komanga Pocket 应用锁" : "关闭 Komanga Pocket 应用锁") {
            self.enabled = value
            self.defaults.set(value, forKey: Self.preference)
        }
    }

    func unlock(using method: PocketVerification = .biometrics) {
        guard locked else { return }
        verify(method, reason: "解锁 Komanga Pocket") { self.locked = false }
    }

    private func verify(_ method: PocketVerification, reason: String, onSuccess: @escaping @MainActor () -> Void) {
        guard active, !busy else { return }
        nextPrompt = nil
        message = nil
        let request = makeAuthentication()
        pending = request
        request.verify(method, reason: reason) { [weak self, weak request] success, code in
            guard let self, let request, self.pending === request else { return }
            self.pending = nil
            if success {
                onSuccess()
                return
            }
            // The biometric sheet may finish while the scene is still inactive.
            // Only hand off once. Cancelling the passcode sheet stays locked.
            if method == .biometrics, let code,
               [.userCancel, .userFallback, .authenticationFailed, .biometryLockout,
                .biometryNotEnrolled, .biometryNotAvailable].contains(code) {
                self.nextPrompt = .passcode
                if self.active { self.unlock(using: .passcode) }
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
