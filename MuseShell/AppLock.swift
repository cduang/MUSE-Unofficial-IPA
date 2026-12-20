import LocalAuthentication
import SwiftUI

/// 面容 ID / 触控 ID / 设备密码解锁。
/// 设置里开启后，启动和从后台回来都要验证。
@MainActor
final class AppLockManager: ObservableObject {
    @Published private(set) var isUnlocked: Bool
    @Published private(set) var isAuthenticating = false

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "faceIDLock")
    }

    init() {
        isUnlocked = !UserDefaults.standard.bool(forKey: "faceIDLock")
    }

    func lockIfEnabled() {
        if isEnabled {
            isUnlocked = false
        }
    }

    func unlock() async {
        guard isEnabled, !isUnlocked, !isAuthenticating else {
            isUnlocked = true
            return
        }
        isAuthenticating = true
        defer { isAuthenticating = false }

        let context = LAContext()
        context.localizedFallbackTitle = "输入密码"
        var error: NSError?
        let policy: LAPolicy = .deviceOwnerAuthentication
        guard context.canEvaluatePolicy(policy, error: &error) else {
            // 设备没设密码/面容时不锁死用户。
            isUnlocked = true
            return
        }
        do {
            let success = try await context.evaluatePolicy(
                policy,
                localizedReason: "解锁 Muse"
            )
            isUnlocked = success
        } catch {
            isUnlocked = false
        }
    }

    /// 设置里开关时先验证一次，验证通过才改状态。
    func setEnabled(_ enabled: Bool) async -> Bool {
        if !enabled {
            UserDefaults.standard.set(false, forKey: "faceIDLock")
            isUnlocked = true
            return true
        }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return false
        }
        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "开启面容 ID 解锁"
            )
            if success {
                UserDefaults.standard.set(true, forKey: "faceIDLock")
                isUnlocked = true
            }
            return success
        } catch {
            return false
        }
    }

    var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "面容 ID"
        case .touchID: return "触控 ID"
        default: return "设备密码"
        }
    }
}

struct LockScreenView: View {
    @ObservedObject var lock: AppLockManager

    var body: some View {
        ZStack {
            AppTheme.heroGradient
                .ignoresSafeArea()
            VStack(spacing: 20) {
                AvatarView(size: 92)
                Text("Muse 已锁定")
                    .font(.title2.bold())
                    .foregroundColor(.white)
                Text("用\(lock.biometryName)解锁后继续")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.85))
                Button {
                    Task { await lock.unlock() }
                } label: {
                    HStack(spacing: 8) {
                        if lock.isAuthenticating {
                            ProgressView()
                                .tint(.white)
                        } else {
                            Image(systemName: "faceid")
                        }
                        Text("解锁")
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 13)
                    .background(Color.white.opacity(0.2), in: Capsule())
                    .foregroundColor(.white)
                }
                .buttonStyle(.plain)
                .disabled(lock.isAuthenticating)
            }
        }
        .task {
            await lock.unlock()
        }
    }
}
