import SwiftUI

struct ChatView: View {
    @ObservedObject var model: WebViewModel
    @ObservedObject var engine: ChatEngine
    var onOpenWeb: () -> Void

    @State private var draft = ""
    @State private var showChatList = false
    @State private var selectedPath = "/"
    @State private var sideChatsExpanded = true
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            messageList
            if let status = engine.statusText {
                statusBar(status)
            }
            inputBar
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .onAppear {
            model.refreshAuthStatus()
            model.refreshIdentity()
            model.refreshChatList()
        }
        .sheet(isPresented: $showChatList) {
            chatListSheet
        }
    }

    // MARK: - 对话列表

    private var chatListSheet: some View {
        NavigationStack {
            List {
                Section {
                    chatRow(ChatListItem(title: "主聊天", path: "/", isMain: true))
                }
                Section {
                    DisclosureGroup(isExpanded: $sideChatsExpanded) {
                        let sideChats = model.chatList.filter { !$0.isMain }
                        if sideChats.isEmpty {
                            Text(model.isRefreshingChats ? "正在读取…" : "还没有读到旁聊。点下方刷新列表；还不行先到网页页打开侧边栏确认旁聊在，再回来刷新。")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                        ForEach(sideChats) { item in
                            chatRow(item)
                        }
                    } label: {
                        HStack {
                            Text("旁聊")
                                .font(.headline)
                            Spacer()
                            Text("\(model.chatList.filter { !$0.isMain }.count)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                Section {
                    Button {
                        createSideChat()
                    } label: {
                        Label("新建旁聊", systemImage: "plus.circle.fill")
                    }
                    Button {
                        model.refreshChatList()
                    } label: {
                        HStack {
                            Label("刷新列表", systemImage: "arrow.clockwise")
                            Spacer()
                            if model.isRefreshingChats {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(model.isRefreshingChats)
                    if let status = model.chatListStatus {
                        Text(status)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    if !model.chatListDiagnostics.isEmpty {
                        Button {
                            UIPasteboard.general.string = model.chatListDiagnostics
                        } label: {
                            Label("复制诊断信息", systemImage: "doc.on.doc")
                        }
                    }
                }
            }
            .navigationTitle("对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showChatList = false }
                }
            }
            .onAppear {
                model.refreshChatList()
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func chatRow(_ item: ChatListItem) -> some View {
        Button {
            selectChat(item)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.isMain ? "bubble.left.and.bubble.right.fill" : "text.bubble.fill")
                    .foregroundColor(AppTheme.accent)
                Text(item.title)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer()
                if selectedPath == item.path {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(AppTheme.accent)
                }
            }
        }
        .disabled(engine.isWorking)
    }

    private func selectChat(_ item: ChatListItem) {
        selectedPath = item.path
        engine.switchThread(item.path)
        model.open(path: item.path)
        showChatList = false
    }

    private func createSideChat() {
        model.createSideChat { clicked in
            if clicked {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let path = model.currentURL?.path ?? "/"
                    selectedPath = path
                    engine.switchThread(path)
                    model.refreshChatList()
                }
            } else {
                onOpenWeb()
            }
            showChatList = false
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                model.refreshChatList()
                showChatList = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.title3)
                    .foregroundColor(AppTheme.accent)
            }
            AvatarView(size: 42, avatarURL: model.identity.avatarURL)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.museName)
                    .font(.headline)
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.isLoggedIn == true ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 7, height: 7)
                    Text(model.isLoggedIn == true ? "在线" : "未确认登录，去网页页登录")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            Menu {
                Button {
                    onOpenWeb()
                } label: {
                    Label("打开网页版（审批/文件）", systemImage: "safari")
                }
                Button(role: .destructive) {
                    engine.clearHistory()
                } label: {
                    Label("清空本地记录", systemImage: "trash")
                }
                .disabled(engine.isWorking)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundColor(AppTheme.accent)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - 消息列表

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if engine.messages.isEmpty {
                        emptyState
                    }
                    ForEach(engine.messages) { message in
                        MessageBubble(message: message, avatarURL: model.identity.avatarURL)
                            .id(message.id)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                }
                .padding(16)
            }
            .onChange(of: engine.messages) { _ in
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .onAppear {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            AvatarView(size: 76, avatarURL: model.identity.avatarURL)
                .padding(.top, 48)
            Text("和 \(model.museName) 聊聊")
                .font(.title3.bold())
            Text("这是原生聊天界面，消息发到你自己的 Muse。\n审批、文件和作品在网页页处理。")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 10) {
                suggestionChip("今天有什么需要我跟进的？")
                suggestionChip("帮我看看 eBay 店铺最近的情况")
                suggestionChip("给我一个今天的工作计划")
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
    }

    private func suggestionChip(_ text: String) -> some View {
        Button {
            draft = text
            send()
        } label: {
            Text(text)
                .font(.subheadline)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.06), lineWidth: 1))
                .foregroundColor(.primary)
        }
        .buttonStyle(.plain)
        .disabled(engine.isWorking)
    }

    // MARK: - 状态与输入

    private func statusBar(_ status: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(status)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer()
            Button("停止等待") {
                engine.cancelWaiting()
            }
            .font(.caption.bold())
            .foregroundColor(.red)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("给 \(model.museName) 发消息…", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                )

            Button {
                send()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.body.bold())
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(
                        Circle().fill(canSend ? AppTheme.accent : Color.secondary.opacity(0.35))
                    )
            }
            .disabled(!canSend)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !engine.isWorking
    }

    private func send() {
        let text = draft
        draft = ""
        engine.send(text, webView: model.webView)
    }
}

private struct MessageBubble: View {
    var message: ChatMessage
    var avatarURL: String?

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if message.role == .assistant {
                AvatarView(size: 30, avatarURL: avatarURL)
                bubble
                Spacer(minLength: 44)
            } else {
                Spacer(minLength: 44)
                bubble
            }
        }
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if message.content.isEmpty && message.status != .failed {
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(Color.secondary.opacity(0.55))
                            .frame(width: 7, height: 7)
                            .opacity(0.35 + Double(index) * 0.3)
                    }
                }
                .padding(.vertical, 4)
            } else if !message.content.isEmpty {
                Text(markdownText)
                    .font(.body)
                    .textSelection(.enabled)
            }

            if let error = message.error {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                    Text(error)
                        .font(.caption)
                }
                .foregroundColor(message.role == .user ? Color.white.opacity(0.9) : Color.red)
            }

            Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                .font(.caption2)
                .foregroundColor(message.role == .user ? Color.white.opacity(0.7) : Color.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(bubbleBackground)
        .foregroundColor(message.role == .user ? .white : .primary)
        .contextMenu {
            if !message.content.isEmpty {
                Button {
                    UIPasteboard.general.string = message.content
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }
            }
        }
    }

    private var markdownText: AttributedString {
        (try? AttributedString(
            markdown: message.content,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(message.content)
    }

    private var bubbleBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(message.role == .user
                ? AnyShapeStyle(AppTheme.heroGradient)
                : AnyShapeStyle(Color(.secondarySystemGroupedBackground)))
            .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 1)
    }
}
