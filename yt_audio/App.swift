// 選單列 app：圖示 + popover 裡的小面板。不在 Dock 出現。
import AppKit
import Combine
import SwiftUI

@main
enum YTAudioApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// 面板上網址欄位的內容；放在 delegate 才能在打開 popover 時從剪貼簿預先填入。
@MainActor
final class PanelState: ObservableObject {
    @Published var urlText = ""
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = PlayerModel()
    private let panelState = PanelState()
    private var statusItem: NSStatusItem?
    private var nowPlaying: NowPlaying?
    private let popover = NSPopover()
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        nowPlaying = NowPlaying(model: model)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        statusItem = item
        updateIcon(playing: false)

        let host = NSHostingController(rootView: PanelView(model: model, state: panelState))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient

        model.$isPlaying.removeDuplicates()
            .sink { [weak self] playing in self?.updateIcon(playing: playing) }
            .store(in: &cancellables)
    }

    private func updateIcon(playing: Bool) {
        let name = playing ? "headphones.circle.fill" : "headphones"
        statusItem?.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "YouTube Audio")
    }

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        // 剪貼簿是 YouTube 網址就預先填入（只填，不自動播）。
        if panelState.urlText.isEmpty,
           let clip = NSPasteboard.general.string(forType: .string),
           let url = normalizeYouTubeURL(clip) {
            panelState.urlText = url
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct PanelView: View {
    @ObservedObject var model: PlayerModel
    @ObservedObject var state: PanelState
    @State private var dragPosition: Double?   // 拖動中的秒數；放開才真的跳轉

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("貼上 YouTube 網址…", text: $state.urlText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                if model.isLoading {
                    ProgressView().controlSize(.small).frame(width: 44)
                } else {
                    Button("播放", action: submit)
                        .disabled(state.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Text(model.title ?? "尚未播放")
                .font(.headline)
                .lineLimit(2)
            if let duration = model.duration, duration > 0 {
                VStack(spacing: 2) {
                    Slider(
                        value: Binding(get: { dragPosition ?? model.elapsed },
                                       set: { dragPosition = $0 }),
                        in: 0...duration,
                        onEditingChanged: { editing in
                            guard !editing, let target = dragPosition else { return }
                            model.jump(to: target)
                            dragPosition = nil
                        }
                    )
                    .controlSize(.small)
                    HStack {
                        Text(formatTime(dragPosition ?? model.elapsed))
                        Spacer()
                        Text(formatTime(duration))
                    }
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                }
            } else {
                // 直播或尚未播放：沒有總長度，只顯示已播時間
                Text(formatTime(model.elapsed))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button { model.skip(by: -skipBackSeconds) } label: { Image(systemName: "gobackward.15") }
                Button { Task { await model.togglePlayPause() } } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 16)
                }
                Button { model.skip(by: skipForwardSeconds) } label: { Image(systemName: "goforward.30") }
                Spacer()
                Picker("速度", selection: Binding(get: { model.rate }, set: { model.setRate($0) })) {
                    ForEach(playbackRates, id: \.self) { r in
                        Text(String(format: "%gx", r)).tag(r)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            .disabled(model.title == nil)

            HStack(spacing: 6) {
                Image(systemName: "speaker.fill")
                Slider(value: Binding(get: { Double(model.volume) }, set: { model.setVolume(Float($0)) }), in: 0...1)
                    .controlSize(.small)
                Image(systemName: "speaker.wave.3.fill")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let message = model.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                Spacer()
                Button("結束") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private func submit() {
        let text = state.urlText
        Task { await model.open(text) }
    }
}
