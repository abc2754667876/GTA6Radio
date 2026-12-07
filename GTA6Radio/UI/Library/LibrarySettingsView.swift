import SwiftUI
import UniformTypeIdentifiers

struct LibrarySettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var controller: RadioAudioController
    @ObservedObject var libraryManager: RadioLibraryManager
    @ObservedObject private var l10n = LocalizationManager.shared

    @State private var showPicker = false
    @State private var showClearPlaybackConfirmation = false
    @State private var draftCustomURL: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(l10n.isChinese ? "界面语言 / Language" : "Language", selection: $l10n.language) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    }

                    Picker(l10n.isChinese ? "电台界面风格" : "Radio Interface", selection: $controller.displayMode) {
                        ForEach(RadioDisplayMode.allCases) { mode in
                            Text(mode.localizedTitle).tag(mode)
                        }
                    }

                    Picker(l10n.isChinese ? "电台播放模式" : "Station Playback Mode", selection: $controller.playbackMode) {
                        ForEach(RadioPlaybackMode.allCases) { mode in
                            Text(mode.localizedTitle).tag(mode)
                        }
                    }

                    Picker(l10n.isChinese ? "DJ 串词与广告频率" : "DJ & Commercial Cadence", selection: $controller.djCadence) {
                        ForEach(DJCadence.allCases) { cadence in
                            Text(cadence.localizedTitle).tag(cadence)
                        }
                    }

                    Picker(l10n.isChinese ? "锁屏 / 耳机切歌按键" : "Lock Screen / Remote Next Button", selection: $controller.steeringWheelMode) {
                        ForEach(SteeringWheelMode.allCases) { mode in
                            Text(mode.localizedTitle).tag(mode)
                        }
                    }

                    Toggle(l10n.isChinese ? "FM 调频电流声与旋钮音效" : "FM Static & Dial Click SFX", isOn: $controller.staticSFXEnabled)
                    Toggle(l10n.isChinese ? "真实电台 DJ 叠播混音" : "Authentic DJ Voice-Over Mix", isOn: $controller.djVoiceOverMixEnabled)
                    Toggle(l10n.isChinese ? "Leonida 动态过场背景" : "Leonida Backdrop Slideshow", isOn: $controller.showBackdropSlideshow)
                } header: {
                    Text(l10n.isChinese ? "交互与收听体验" : "Radio Behavior & Realism")
                }

                Section {
                    Button(role: .destructive) {
                        showClearPlaybackConfirmation = true
                    } label: {
                        Label(
                            l10n.isChinese ? "清除所有电台的播放状态" : "Clear All Station Playback States",
                            systemImage: "arrow.counterclockwise"
                        )
                    }
                } header: {
                    Text(l10n.isChinese ? "逐台续播" : "Resume Each Station")
                } footer: {
                    Text(l10n.isChinese
                         ? "清除后，各电台将在逐台续播模式下从头播放；若当前正以此模式收听电台，也会立即从头开始。"
                         : "Stations start from the beginning in resume mode. A station currently playing in that mode restarts immediately.")
                }

                Section {
                    Toggle(
                        l10n.isChinese ? "启用自定义远端源" : "Enable Custom Remote Source",
                        isOn: $libraryManager.useCustomRemoteSource
                    )

                    HStack(spacing: 8) {
                        TextField(
                            l10n.isChinese ? "输入 manifest.json 或音频目录链接（默认空白）" : "Enter manifest.json or audio base URL",
                            text: $draftCustomURL
                        )
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .opacity(libraryManager.useCustomRemoteSource ? 1.0 : 0.72)

                        Button(l10n.isChinese ? "保存" : "Save") {
                            libraryManager.saveCustomRemoteURL(draftCustomURL)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LeonidaTheme.coralPink)
                        .controlSize(.small)
                    }

                    if libraryManager.remoteManifestOrBaseURL.isEmpty {
                        Text(l10n.isChinese
                             ? "默认不预填任何远端源；输入地址后点击「保存」才会写入存储"
                             : "Blank by default; enter a URL above and tap Save to store it")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if !libraryManager.useCustomRemoteSource {
                        Text(l10n.isChinese
                             ? "已关闭自定义远端源（已保存的链接保留不删除，重新打开开关即可恢复使用）"
                             : "Custom remote disabled (saved URL stays preserved and can be re-enabled anytime)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Button {
                            libraryManager.saveCustomRemoteURL(draftCustomURL)
                            Task {
                                await libraryManager.syncRemoteSource()
                            }
                        } label: {
                            if libraryManager.isRefreshingRemote {
                                ProgressView()
                            } else {
                                Label(
                                    l10n.isChinese ? "同步并立即生效" : "Sync & Apply Now",
                                    systemImage: "icloud.and.arrow.down"
                                )
                            }
                        }

                        Spacer()

                        Text("\(l10n.isChinese ? "缓存：" : "Cache: ")\(ByteCountFormatter.string(fromByteCount: libraryManager.totalCachedByteCount(), countStyle: .file))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Toggle(
                        l10n.isChinese ? "启用 gtamusic.fun 备用试用源" : "Enable gtamusic.fun Backup Source",
                        isOn: $libraryManager.useGTAMusicFunSource
                    )

                    Toggle(
                        l10n.isChinese ? "自动离线缓存听过的电台" : "Auto-Cache Listened Stations",
                        isOn: $libraryManager.autoCacheEnabled
                    )

                    Text(l10n.isChinese
                         ? "开启后，收听过的电台会在后台自动把当前与后续音频缓存到本地，户外弱网/无网也能秒开播放。"
                         : "Automatically caches listened stations in the background so cellular or offline playback starts instantly.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if libraryManager.totalCachedByteCount() > 0 {
                        Button(role: .destructive) {
                            libraryManager.clearAllCache()
                        } label: {
                            Label(
                                l10n.isChinese ? "清空全部离线缓存" : "Clear All Offline Cache",
                                systemImage: "trash"
                            )
                        }
                    }

                    if let msg = libraryManager.lastSyncMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(LeonidaTheme.coralPink)
                    }
                } header: {
                    Text(l10n.isChinese ? "远端流媒体与备用音源（二选一互斥，切换立即生效）" : "Remote Streaming & Backup Sources (Mutually Exclusive)")
                } footer: {
                    Text(l10n.isChinese
                         ? "两个在线音源每次只能启用一个：开启「gtamusic.fun 备用试用源」会自动关闭「自定义远端源」，反之亦然；但您的自定义链接会始终保留不被删除。本地 / 离线缓存优先级高于在线音源。"
                         : "Only one online source may be active at a time: enabling Backup automatically turns OFF Custom Remote (and vice versa) without erasing your saved URL.")
                }

                Section {
                    Button {
                        showPicker = true
                    } label: {
                        Label(
                            l10n.isChinese ? "导入已转码的 .m4a 文件或电台文件夹" : "Import Converted .m4a Files or Station Folder",
                            systemImage: "folder.badge.plus"
                        )
                    }

                    Button {
                        libraryManager.rescanLocalLibrary()
                    } label: {
                        Label(
                            l10n.isChinese ? "重新扫描手机本地目录 (Documents/Stations)" : "Rescan iPhone Files (Documents/Stations)",
                            systemImage: "arrow.clockwise"
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(l10n.isChinese ? "大体积 .ogg 本地电台导入说明" : "Tip for Large .ogg Libraries")
                            .font(.subheadline.weight(.semibold))
                        Text(l10n.isChinese
                             ? "iOS 原生不支持直接解码 .ogg，可使用项目里的 scripts/prepare_radio_pack.py 转码为轻量 .m4a，然后拖入「文件」App 的 Stations 目录，或上传至 Cloudflare R2 / NAS 通过上方自定义远端源播放。"
                             : "iOS AVFoundation cannot decode .ogg directly. Use scripts/prepare_radio_pack.py on Mac to convert .ogg → .m4a, then import into Stations or host on Cloudflare R2 / NAS.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text(l10n.isChinese ? "本地离线音频包" : "Local Audio Pack")
                }

                Section {
                    ForEach(RadioCatalog.shared.playableStations) { station in
                        let status = libraryManager.sourceStatus(for: station.id)
                        let lib = libraryManager.library(for: station.id)
                        let cachedCount = libraryManager.cachedClipsCountByStation[station.id] ?? 0
                        let totalCount = libraryManager.totalClipsCountByStation[station.id] ?? 0
                        HStack {
                            StationEmblemView(station: station, size: 36, isSelected: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(station.name)
                                    .font(.subheadline.weight(.semibold))
                                Text(stationSubtitle(lib: lib, status: status, cached: cachedCount, total: totalCount))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if status == .remoteStream {
                                HStack(spacing: 6) {
                                    if cachedCount > 0 {
                                        Button(l10n.isChinese ? "清除" : "Clear") {
                                            libraryManager.clearCache(for: station.id)
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(.red)
                                        .controlSize(.mini)
                                    }
                                    if libraryManager.downloadingStations.contains(station.id) {
                                        ProgressView()
                                    } else {
                                        Button(l10n.isChinese ? "缓存" : "Cache") {
                                            Task {
                                                await libraryManager.downloadStationOffline(station.id)
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                }
                            } else if status == .cachedOffline {
                                Button(l10n.isChinese ? "清除" : "Clear") {
                                    libraryManager.clearCache(for: station.id)
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                                .controlSize(.mini)
                            } else {
                                Text(status.localizedBadgeText)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text(l10n.isChinese
                         ? "电台音源状态 (\(RadioCatalog.shared.playableStations.count) 台)"
                         : "Station Library Status (\(RadioCatalog.shared.playableStations.count))")
                }

                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Vice Radio")
                                .font(.headline.weight(.bold))
                            Text(l10n.isChinese
                                 ? "版本 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")"
                                 : "Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("by PorkLegoGuy")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(LeonidaTheme.coralPink)
                    }

                    if let projectRepoURL = URL(string: "https://github.com/PorkLegoGuy/GTA6Radio") {
                        Link(destination: projectRepoURL) {
                            Label(
                                l10n.isChinese
                                    ? "本项目开源地址（PorkLegoGuy/GTA6Radio）"
                                    : "Project GitHub (PorkLegoGuy/GTA6Radio)",
                                systemImage: "chevron.left.forwardslash.chevron.right"
                            )
                        }
                    }

                    Text(l10n.isChinese
                         ? "本项目设计灵感、电台曲目数据以及默认备用试用音源均来自原作者 ShrikarT 的开源项目 gtamusic.fun（gta-radio-player），特此致谢。"
                         : "Design inspiration, station metadata, and the backup test audio source come from original author ShrikarT's open-source project gtamusic.fun (gta-radio-player).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)

                    if let authorRepoURL = URL(string: "https://github.com/ShrikarT/gta-radio-player") {
                        Link(destination: authorRepoURL) {
                            Label(
                                l10n.isChinese
                                    ? "原作者 GitHub（ShrikarT/gta-radio-player）"
                                    : "Original Author GitHub (ShrikarT/gta-radio-player)",
                                systemImage: "arrow.up.right.square"
                            )
                        }
                    }

                    if let authorSiteURL = URL(string: "https://gtamusic.fun") {
                        Link(destination: authorSiteURL) {
                            Label(
                                l10n.isChinese
                                    ? "原作者项目网站（gtamusic.fun）"
                                    : "Original Project Website (gtamusic.fun)",
                                systemImage: "globe"
                            )
                        }
                    }
                } header: {
                    Text(l10n.isChinese ? "关于" : "About")
                } footer: {
                    Text(l10n.isChinese
                         ? "采用 MIT 协议开源。所有 GTA VI 电台名称、台标与素材商标均归 Rockstar Games 及其权利人所有；本应用不包含任何受版权保护的游戏音频文件。"
                         : "Open-sourced under the MIT License. All GTA VI station names and logos remain trademarks of Rockstar Games and their respective rights holders; this app bundles no copyrighted game audio.")
                }
            }
            .navigationTitle(l10n.isChinese ? "电台与音源设置" : "Stations & Sources")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(l10n.isChinese ? "完成" : "Done") { dismiss() }
                }
            }
            .onAppear {
                draftCustomURL = libraryManager.remoteManifestOrBaseURL
            }
            .alert(
                l10n.isChinese ? "清除所有电台的播放状态？" : "Clear all station playback states?",
                isPresented: $showClearPlaybackConfirmation
            ) {
                Button(l10n.isChinese ? "取消" : "Cancel", role: .cancel) {}
                Button(l10n.isChinese ? "清除并从头播放" : "Clear and Restart", role: .destructive) {
                    controller.clearAllStationPlaybackStates()
                }
            } message: {
                Text(l10n.isChinese
                     ? "所有电台的续播位置将被清除。若当前正以逐台续播模式收听电台，该电台会立即从头播放。此操作无法撤销。"
                     : "All saved station positions will be cleared. A station currently playing in resume mode will restart immediately. This cannot be undone.")
            }
            .sheet(isPresented: $showPicker) {
                DocumentLibraryPicker { urls in
                    Task {
                        await libraryManager.importFromDocumentPicker(urls: urls)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func stationSubtitle(lib: StationAudioLibrary?, status: StationSourceStatus, cached: Int, total: Int) -> String {
        guard let lib else {
            return l10n.isChinese ? "内置演示合成器 + 实时曲目表" : "Built-in Demo Synth + Real Tracklist"
        }
        let cacheBadge: String
        if status == .remoteStream && cached > 0 && total > 0 {
            cacheBadge = l10n.isChinese ? " • 已缓存 \(cached)/\(total)" : " • Cached \(cached)/\(total)"
        } else {
            cacheBadge = ""
        }
        if lib.continuous != nil {
            return (l10n.isChinese ? "\(status.localizedTitle) • 完整连续电台流" : "\(status.localizedTitle) • Continuous Mix") + cacheBadge
        }
        if l10n.isChinese {
            return "\(status.localizedTitle) • \(lib.tracks.count) 曲, \(lib.djClips.count) DJ, \(lib.ads.count) 广告\(cacheBadge)"
        }
        return "\(status.localizedTitle) • \(lib.tracks.count) tracks, \(lib.djClips.count) DJ, \(lib.ads.count) ads\(cacheBadge)"
    }
}

private struct DocumentLibraryPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types: [UTType] = [.folder, .audio, .mpeg4Audio, .mp3]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}
