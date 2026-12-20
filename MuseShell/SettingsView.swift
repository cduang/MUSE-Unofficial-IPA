import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: WebViewModel
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("desktopUA") private var desktopUA = false
    @State private var showClearCacheConfirm = false
    @State private var showSignOutConfirm = false

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        Form {
            Section("外观") {
                Picker("主题", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                .pickerStyle(.segmented)
            }

            Section {
                Toggle("桌面版网页", isOn: $desktopUA)
                    .onChange(of: desktopUA) { enabled in
                        model.setDesktopUserAgent(enabled)
                    }
            } header: {
                Text("网页")
            } footer: {
                Text("开启后以桌面浏览器身份加载 muse.ai，界面信息更全，但字会更小。切换后页面会自动刷新。")
            }

            Section("数据") {
                Button("清除网页缓存") {
                    showClearCacheConfirm = true
                }
                Button("退出登录", role: .destructive) {
                    showSignOutConfirm = true
                }
            }

            Section("关于") {
                LabeledContent("版本", value: versionText)
                LabeledContent("最低系统", value: "iOS 16.0")
                Link(destination: URL(string: "https://github.com/cduang/MUSE-Unofficial-IPA")!) {
                    HStack {
                        Text("GitHub 仓库")
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .foregroundColor(.secondary)
                    }
                }
                Text("非官方自用客户端，界面为原生外壳加 muse.ai 网页。没有原生推送通知和桌面小组件。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("设置")
        .confirmationDialog("清除网页缓存？", isPresented: $showClearCacheConfirm, titleVisibility: .visible) {
            Button("清除缓存", role: .destructive) {
                model.clearCache()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清缓存，不会退出登录。")
        }
        .confirmationDialog("退出登录？", isPresented: $showSignOutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                model.signOut()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会清除全部网页数据，下次需要重新登录。")
        }
    }
}
