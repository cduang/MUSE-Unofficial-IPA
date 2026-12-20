import SwiftUI

struct ContentView: View {
    @StateObject private var model = WebViewModel()

    var body: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()

            MuseWebView(model: model)
                .ignoresSafeArea()

            if model.isLoading && model.progress < 1 {
                VStack {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                    Spacer()
                }
            }

            if let message = model.errorMessage {
                VStack(spacing: 16) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("页面加载失败")
                        .font(.headline)
                    Text(message)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button("重新加载") {
                            model.reload()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("回到首页") {
                            model.loadHome()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(32)
            }
        }
    }
}
