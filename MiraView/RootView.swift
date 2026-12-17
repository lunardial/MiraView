import SwiftUI

struct PlayerSelection: Identifiable {
    let id = UUID()
    let index: Int
}

struct RootView: View {
    @AppStorage(AppSettings.mirakurunURLKey) private var mirakurunURL = ""
    @AppStorage(AppSettings.showSubchannelsKey) private var showSubchannels = false
    @StateObject private var store = ChannelStore()
    @State private var showSettings = false
    @State private var playing: PlayerSelection?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("MiraView")
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                    }
                }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .fullScreenCover(item: $playing) { selection in
            if let client = store.client {
                PlayerView(store: store, client: client, startIndex: selection.index)
            }
        }
        .task(id: mirakurunURL) {
            await reload()
        }
        .onAppear {
            store.showSubchannels = showSubchannels
            if mirakurunURL.normalizedBaseURL == nil { showSettings = true }
        }
        .onChange(of: showSubchannels) { newValue in
            store.showSubchannels = newValue
        }
    }

    @ViewBuilder
    private var content: some View {
        if mirakurunURL.normalizedBaseURL == nil {
            VStack(spacing: 12) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.largeTitle)
                Text("右上の歯車から、Mirakurunのアドレスを設定してください。")
                    .multilineTextAlignment(.center)
            }
            .padding()
        } else if store.isLoading && store.services.isEmpty {
            ProgressView("チャンネルを取得中…")
        } else if let error = store.errorMessage, store.services.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                Text("Mirakurunに接続できませんでした")
                    .font(.headline)
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("再試行") { Task { await reload() } }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        } else {
            List {
                ForEach(store.sections) { section in
                    Section(section.title) {
                        ForEach(section.services) { service in
                            Button {
                                if let index = store.visibleServices.firstIndex(of: service) {
                                    playing = PlayerSelection(index: index)
                                }
                            } label: {
                                ChannelRow(service: service, program: store.nowPlaying[service.id])
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
            .refreshable { await reload() }
        }
    }

    private func reload() async {
        guard let url = mirakurunURL.normalizedBaseURL else { return }
        await store.load(baseURL: url)
    }
}

struct ChannelRow: View {
    let service: MirakurunService
    let program: String?

    var body: some View {
        HStack(spacing: 12) {
            Text(service.remoteControlKeyId.map(String.init) ?? "–")
                .font(.headline.monospacedDigit())
                .frame(width: 32)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(service.name)
                    .font(.body.weight(.semibold))
                Text(program ?? " ")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "play.circle")
                .foregroundStyle(.tint)
        }
        .contentShape(Rectangle())
    }
}

struct SettingsView: View {
    @AppStorage(AppSettings.mirakurunURLKey) private var mirakurunURL = ""
    @AppStorage(AppSettings.showSubchannelsKey) private var showSubchannels = false
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("192.168.1.10:40772", text: $draft)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Mirakurunのアドレス")
                } footer: {
                    Text("IPアドレスとポートを入力します（http:// は省略できます）。")
                }
                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        if testing { ProgressView() } else { Text("接続テスト") }
                    }
                    if let testResult {
                        Text(testResult).font(.footnote)
                    }
                }
                Section {
                    Toggle("サブチャンネルを表示", isOn: $showSubchannels)
                } footer: {
                    Text("オフにすると、NHK総合の021と022のような同じ局の2つ目以降のチャンネルを、一覧と切り替えから外します。")
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        mirakurunURL = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        dismiss()
                    }
                    .disabled(draft.normalizedBaseURL == nil)
                }
            }
            .onAppear { draft = mirakurunURL }
        }
    }

    private func test() async {
        guard let url = draft.normalizedBaseURL else {
            testResult = "アドレスの形式が正しくありません"
            return
        }
        testing = true
        defer { testing = false }
        do {
            let services = try await MirakurunClient(baseURL: url).services()
            let tv = services.filter { $0.type == 1 }.count
            testResult = "接続できました（TVサービス \(tv) 件）"
        } catch {
            testResult = "接続できませんでした：\(error.localizedDescription)"
        }
    }
}
