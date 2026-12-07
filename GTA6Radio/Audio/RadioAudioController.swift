import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit

extension Notification.Name {
    static let gta6RadioStateDidChange = Notification.Name("gta6RadioStateDidChange")
}

@MainActor
final class RadioAudioController: ObservableObject {
    static let shared = RadioAudioController()

    // MARK: - Playback & UI State
    @Published private(set) var currentStation: RadioStation = RadioCatalog.shared.playableStations.first ?? .radioOff
    @Published private(set) var lastPlayableStationID: String = RadioCatalog.shared.playableStations.first?.id ?? "flash-fm"
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isBuffering: Bool = false

    @Published private(set) var currentTrackTitle: String = LocalizationManager.t("点击播放开始调频", "Press Play to Tune")
    @Published private(set) var currentArtist: String = ""
    @Published private(set) var currentSegmentKind: BroadcastSegmentKind = .off
    @Published private(set) var currentSourceStatus: StationSourceStatus = .builtInDemo

    var isRadioMuted: Bool {
        !isPlaying || currentStation.isRadioOff
    }

    @Published var activeTier: RadioTier = .liveRadio {
        didSet {
            if oldValue != activeTier {
                HapticManager.shared.heavySwitch()
                NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
            }
        }
    }

    @Published var displayMode: RadioDisplayMode {
        didSet { UserDefaults.standard.set(displayMode.rawValue, forKey: "gta6.displayMode") }
    }

    @Published var playbackMode: RadioPlaybackMode {
        didSet {
            guard oldValue != playbackMode else { return }
            if oldValue == .resume { saveStationPosition(force: true) }
            UserDefaults.standard.set(playbackMode.rawValue, forKey: "gta6.playbackMode")
            if isPlaying && activeTier == .liveRadio && !currentStation.isRadioOff {
                suppressPositionSave = true
                tuneToStation(currentStation, playStatic: false)
                suppressPositionSave = false
            } else if activeTier == .liveRadio {
                refreshMetadataPreviewOnly()
            }
        }
    }

    @Published var djCadence: DJCadence {
        didSet {
            UserDefaults.standard.set(djCadence.rawValue, forKey: "gta6.djCadence")
            if isPlaying && activeTier == .liveRadio && !currentStation.isRadioOff {
                tuneToStation(currentStation, playStatic: false)
            }
        }
    }

    @Published var steeringWheelMode: SteeringWheelMode {
        didSet { UserDefaults.standard.set(steeringWheelMode.rawValue, forKey: "gta6.steeringWheelMode") }
    }

    @Published var staticSFXEnabled: Bool {
        didSet { UserDefaults.standard.set(staticSFXEnabled, forKey: "gta6.staticSFXEnabled") }
    }

    @Published var djVoiceOverMixEnabled: Bool {
        didSet { UserDefaults.standard.set(djVoiceOverMixEnabled, forKey: "gta6.djVoiceOverMixEnabled") }
    }

    @Published var showBackdropSlideshow: Bool {
        didSet { UserDefaults.standard.set(showBackdropSlideshow, forKey: "gta6.showBackdropSlideshow") }
    }

    @Published var isScrubbingSelector: Bool = false
    @Published var staticFlashCounter: Int = 0

    @Published private(set) var favoriteStationIDs: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(favoriteStationIDs), forKey: "gta6.favorites")
            NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
        }
    }

    // On-Demand state
    @Published private(set) var currentEpisode: OnDemandEpisode?
    @Published private(set) var episodeElapsed: TimeInterval = 0
    @Published private(set) var episodeDuration: TimeInterval = 0

    // MARK: - Audio Internals
    private let player = AVPlayer()
    private let djOverlayPlayer = AVPlayer()
    private let staticNoise = StaticNoiseGenerator()
    private let demoSynth = ProceduralDemoSynth()
    private let libraryManager = RadioLibraryManager.shared
    private let catalog = RadioCatalog.shared

    private var playerItemObserver: NSKeyValueObservation?
    private var timeControlObserver: NSKeyValueObservation?
    private var overlayItemObserver: NSKeyValueObservation?
    private var periodicTimeObserver: Any?
    private var overlayTimeObserver: Any?
    private var endOfItemObserver: NSObjectProtocol?
    private var overlayEndObserver: NSObjectProtocol?
    private var timelineTimer: Timer?
    private var libraryCancellable: AnyCancellable?
    private var tuningTimeoutTask: Task<Void, Never>?
    private var autoCacheTriggerTask: Task<Void, Never>?
    private var volumeRampTimers: [ObjectIdentifier: Timer] = [:]
    private var activeSegment: ResolvedBroadcastSegment?
    private var activeSegmentStationID: String?
    private var activeScheduleIndex: Int?
    private var overlapTriggeredForCurrentSegment: Bool = false
    private var activeOverlaySegment: ResolvedBroadcastSegment?
    private var isPrimaryPlayingMusicBedForOverlay: Bool = false
    private var overlayDuckTriggerTask: Task<Void, Never>?
    private var activePlayingURL: URL?
    private var prewarmedAsset: AVURLAsset?
    private var preloadedNextSegment: ResolvedBroadcastSegment?
    private var currentClipStartedAt: Date = Date()
    private struct StationPosition: Codable {
        let clipID: String?
        let clipPath: String?
        let scheduleIndex: Int?
        let offset: TimeInterval
    }
    private var stationPositions: [String: StationPosition] = [:]
    private var lastPositionSaveAt: Date = .distantPast
    private var suppressPositionSave = false

    private init() {
        let defaults = UserDefaults.standard
        let savedDisplay = defaults.string(forKey: "gta6.displayMode").flatMap(RadioDisplayMode.init(rawValue:))
        self.displayMode = savedDisplay ?? .gta6Carousel
        self.playbackMode = defaults.string(forKey: "gta6.playbackMode")
            .flatMap(RadioPlaybackMode.init(rawValue:)) ?? .resume
        if let data = defaults.data(forKey: "gta6.stationPositions"),
           let positions = try? JSONDecoder().decode([String: StationPosition].self, from: data) {
            self.stationPositions = positions
        }

        let savedCadence = defaults.string(forKey: "gta6.djCadence").flatMap(DJCadence.init(rawValue:))
        self.djCadence = savedCadence ?? .authentic

        let savedWheel = defaults.string(forKey: "gta6.steeringWheelMode").flatMap(SteeringWheelMode.init(rawValue:))
        self.steeringWheelMode = savedWheel ?? .switchStation

        self.staticSFXEnabled = defaults.object(forKey: "gta6.staticSFXEnabled") as? Bool ?? true
        self.djVoiceOverMixEnabled = defaults.object(forKey: "gta6.djVoiceOverMixEnabled") as? Bool ?? true
        self.showBackdropSlideshow = defaults.object(forKey: "gta6.showBackdropSlideshow") as? Bool ?? true

        let legacyDefaults = ["flash-fm", "vice-city-fm", "v-rock", "emotion-98-3"]
        var savedFavs = defaults.stringArray(forKey: "gta6.favorites") ?? []
        if !defaults.bool(forKey: "gta6.favoritesV2Cleaned") {
            let legacySet = Set(legacyDefaults)
            let savedSet = Set(savedFavs)
            if legacySet.isSubset(of: savedSet) {
                savedFavs = savedFavs.filter { !legacySet.contains($0) }
                defaults.set(savedFavs, forKey: "gta6.favorites")
            }
            defaults.set(true, forKey: "gta6.favoritesV2Cleaned")
        }
        self.favoriteStationIDs = Set(savedFavs)

        if let savedStationID = defaults.string(forKey: "gta6.lastStationID"),
           let restored = catalog.station(id: savedStationID),
           !restored.isRadioOff {
            self.currentStation = restored
            self.lastPlayableStationID = restored.id
        }

        for deck in [player, djOverlayPlayer] {
            deck.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            deck.allowsExternalPlayback = true
            deck.automaticallyWaitsToMinimizeStalling = false
        }
        timeControlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observedPlayer, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if observedPlayer.timeControlStatus == .playing,
                   observedPlayer.currentItem?.status == .readyToPlay,
                   self.isPlaying {
                    self.confirmPrimaryPlaybackStarted()
                }
                if !self.currentStation.isRadioOff || self.activeTier == .onDemand {
                    self.updateNowPlayingInfo()
                }
            }
        }

        configureAudioSession()
        configureRemoteCommands()
        refreshMetadataPreviewOnly()
        startTimelineTicker()

        libraryCancellable = libraryManager.$libraryRevision
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                guard self.isPlaying,
                      self.activeTier == .liveRadio,
                      !self.currentStation.isRadioOff else {
                    if self.activeTier == .liveRadio && self.currentSegmentKind != .off {
                        self.refreshMetadataPreviewOnly()
                    }
                    return
                }
                let latestLibrary = self.libraryManager.library(for: self.currentStation.id)
                let latestStatus = latestLibrary?.sourceStatus ?? .builtInDemo
                let latestSegment = BroadcastTimelineEngine.currentSegment(
                    for: self.currentStation,
                    library: latestLibrary,
                    cadence: self.djCadence
                )
                // If background auto-cache just persisted a clip locally, do NOT interrupt an already-playing clip.
                let sameActiveClip: Bool = {
                    guard let activeClip = self.activeSegment?.clip, let latestClip = latestSegment.clip else {
                        return false
                    }
                    if activeClip.id == latestClip.id && activeClip.relativePath == latestClip.relativePath {
                        return true
                    }
                    if let activeURL = self.activePlayingURL,
                       !activeURL.isFileURL,
                       activeURL == latestClip.remoteURL {
                        return true
                    }
                    return false
                }()
                if sameActiveClip {
                    self.currentSourceStatus = latestStatus
                    return
                }

                let latestURL = latestSegment.clip.flatMap { $0.localURL ?? $0.remoteURL }
                if latestStatus != self.currentSourceStatus || latestURL != self.activePlayingURL {
                    self.tuneToStation(self.currentStation, playStatic: false)
                }
            }

        if ProcessInfo.processInfo.arguments.contains("--start-muted") {
            turnRadioOff()
        } else if !ProcessInfo.processInfo.arguments.contains("--no-auto-tune") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 500_000_000)
                if !self.isPlaying && !self.currentStation.isRadioOff {
                    self.tuneToStation(self.currentStation, playStatic: false)
                }
            }
        }
    }

    // MARK: - Public Controls

    func togglePlayPause() {
        if isRadioMuted {
            let target = currentStation.isRadioOff
                ? (catalog.station(id: lastPlayableStationID) ?? catalog.playableStations.first ?? .radioOff)
                : currentStation
            if activeTier == .onDemand, let ep = currentEpisode {
                playEpisode(ep)
            } else {
                tuneToStation(target, playStatic: true)
            }
        } else {
            turnRadioOff()
        }
    }

    func turnRadioOff() {
        HapticManager.shared.heavySwitch()
        saveStationPosition()
        stopAllAudio()
        if currentStation.isRadioOff {
            currentStation = catalog.station(id: lastPlayableStationID)
                ?? catalog.playableStations.first
                ?? .radioOff
        } else {
            lastPlayableStationID = currentStation.id
        }
        isPlaying = false
        currentTrackTitle = LocalizationManager.t("电台已关闭", "Radio Off")
        currentArtist = LocalizationManager.t("车内广播已静音", "Leonida Audio Muted")
        currentSegmentKind = .off
        currentSourceStatus = .builtInDemo
        updateNowPlayingInfo()
        NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
    }

    func pausePlayback() {
        guard isPlaying else { return }
        saveStationPosition()
        tuningTimeoutTask?.cancel()
        tuningTimeoutTask = nil
        autoCacheTriggerTask?.cancel()
        autoCacheTriggerTask = nil
        cancelVolumeRamps()
        player.pause()
        djOverlayPlayer.pause()
        demoSynth.stop()
        staticNoise.stop()
        isPlaying = false
        isBuffering = false
        updateNowPlayingInfo()
        NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
    }

    func tuneToStation(_ station: RadioStation, playStatic: Bool = true) {
        if station.isRadioOff {
            turnRadioOff()
            return
        }

        saveStationPosition()
        activeTier = .liveRadio
        currentEpisode = nil
        activateAudioSessionForPlayback()
        stopDualDeckOverlayAndTimers()

        currentStation = station
        lastPlayableStationID = station.id
        UserDefaults.standard.set(station.id, forKey: "gta6.lastStationID")

        if playStatic {
            staticFlashCounter += 1
            HapticManager.shared.detent()
        }

        let library = libraryManager.library(for: station.id)
        var segment = playbackMode == .resume
            ? resumedSegment(for: station, library: library)
            : BroadcastTimelineEngine.currentSegment(for: station, library: library, cadence: djCadence)
        if !segment.isContinuousRecording,
           playbackMode == .live,
           (segment.segmentDuration - segment.offsetInSegment) < 3.5,
           let nextSeg = BroadcastTimelineEngine.nextSegment(for: station, library: library, cadence: djCadence) {
            segment = nextSeg
        }

        startLiveSegment(segment, library: library, playStatic: playStatic, initialVolume: 1.0)
    }

    private func resumedSegment(for station: RadioStation, library: StationAudioLibrary?) -> ResolvedBroadcastSegment {
        let first = BroadcastTimelineEngine.firstSegment(for: station, library: library, cadence: djCadence)
        if first.clip?.remoteURL?.pathExtension.lowercased() == "m3u8" {
            return BroadcastTimelineEngine.currentSegment(for: station, library: library, cadence: djCadence)
        }
        guard let saved = stationPositions[station.id], saved.offset.isFinite, saved.offset >= 0 else {
            return first
        }
        if let continuous = library?.continuous {
            guard saved.clipID == continuous.id, saved.clipPath == continuous.relativePath else { return first }
            return BroadcastTimelineEngine.continuousSegment(
                for: station,
                clip: continuous,
                offset: saved.offset.truncatingRemainder(dividingBy: max(1, first.segmentDuration))
            )
        }
        if let library, !library.isEmpty {
            let schedule = BroadcastTimelineEngine.buildDynamicSchedule(for: station, library: library, cadence: djCadence)
            let index: Int? = {
                if let savedIndex = saved.scheduleIndex,
                   schedule.indices.contains(savedIndex),
                   schedule[savedIndex].id == saved.clipID,
                   schedule[savedIndex].relativePath == saved.clipPath {
                    return savedIndex
                }
                return schedule.firstIndex { $0.id == saved.clipID && $0.relativePath == saved.clipPath }
            }()
            guard let index,
                  let segment = BroadcastTimelineEngine.segment(for: station, library: library, cadence: djCadence, atIndex: index) else {
                return first
            }
            if saved.offset >= segment.segmentDuration - 0.25 {
                return BroadcastTimelineEngine.segment(for: station, library: library, cadence: djCadence, atIndex: index + 1) ?? first
            }
            return ResolvedBroadcastSegment(
                clip: segment.clip,
                title: segment.title,
                artist: segment.artist,
                kind: segment.kind,
                offsetInSegment: saved.offset,
                segmentDuration: segment.segmentDuration,
                isContinuousRecording: false,
                scheduleIndex: segment.scheduleIndex
            )
        }
        // The built-in demo has no audio file; its virtual timeline can still resume.
        return BroadcastTimelineEngine.currentSegment(
            for: station,
            library: nil,
            cadence: djCadence,
            now: Date(timeIntervalSince1970: saved.offset)
        )
    }

    private func saveStationPosition(force: Bool = false) {
        let overlayIsPrimary = player.currentItem == nil && djOverlayPlayer.currentItem != nil
        guard !suppressPositionSave, (force || playbackMode == .resume),
              activeTier == .liveRadio, isPlaying, !currentStation.isRadioOff,
              activeSegmentStationID == currentStation.id,
              let segment = (overlayIsPrimary ? activeOverlaySegment : nil) ?? activeSegment,
              segment.clip?.remoteURL?.pathExtension.lowercased() != "m3u8" else { return }
        if segment.clip == nil, stationPositions[currentStation.id]?.clipID != nil { return }
        let rawTime = CMTimeGetSeconds(overlayIsPrimary ? djOverlayPlayer.currentTime() : player.currentTime())
        let offset: TimeInterval
        if segment.clip == nil {
            offset = segment.offsetInSegment + Date().timeIntervalSince(currentClipStartedAt)
        } else if !isBuffering && (overlayIsPrimary || player.currentItem != nil) && rawTime.isFinite && rawTime >= 0 {
            offset = rawTime
        } else {
            offset = segment.offsetInSegment
        }
        guard offset.isFinite, offset >= 0 else { return }
        stationPositions[currentStation.id] = StationPosition(
            clipID: segment.clip?.id,
            clipPath: segment.clip?.relativePath,
            scheduleIndex: segment.scheduleIndex,
            offset: offset
        )
        if let data = try? JSONEncoder().encode(stationPositions) {
            UserDefaults.standard.set(data, forKey: "gta6.stationPositions")
        }
        lastPositionSaveAt = Date()
    }

    func clearAllStationPlaybackStates() {
        stationPositions.removeAll()
        UserDefaults.standard.removeObject(forKey: "gta6.stationPositions")
        lastPositionSaveAt = .distantPast

        guard playbackMode == .resume,
              activeTier == .liveRadio,
              !currentStation.isRadioOff,
              activeSegment?.clip?.remoteURL?.pathExtension.lowercased() != "m3u8" else { return }

        if isPlaying {
            // Retuning normally saves the outgoing position; suppress that write after a reset.
            suppressPositionSave = true
            tuneToStation(currentStation, playStatic: false)
            suppressPositionSave = false
        } else {
            refreshMetadataPreviewOnly()
            updateNowPlayingInfo()
        }
    }

    private func startLiveSegment(
        _ segment: ResolvedBroadcastSegment,
        library: StationAudioLibrary?,
        playStatic: Bool,
        initialVolume: Float
    ) {
        saveStationPosition()
        activeSegment = segment
        activeSegmentStationID = currentStation.id
        activeScheduleIndex = segment.scheduleIndex
        overlapTriggeredForCurrentSegment = false
        currentTrackTitle = segment.title
        currentArtist = segment.artist
        currentSegmentKind = segment.kind
        currentSourceStatus = library?.sourceStatus ?? .builtInDemo
        isPlaying = true
        currentClipStartedAt = Date()

        if let clip = segment.clip, let url = clip.localURL ?? clip.remoteURL {
            demoSynth.stop()
            if url.isFileURL && playStatic && staticSFXEnabled {
                staticNoise.triggerTuningBurst(duration: 0.20, includeClick: true)
            }
            playAVURL(
                url,
                startOffset: segment.offsetInSegment,
                duration: segment.segmentDuration,
                isLooping: segment.isContinuousRecording,
                initialVolume: initialVolume,
                startContinuousStatic: staticSFXEnabled && !url.isFileURL,
                includeStaticClick: playStatic,
                segment: segment
            )
            prewarmNextClip(for: currentStation, library: library, fromIndex: segment.scheduleIndex)
        } else {
            activePlayingURL = nil
            prewarmedAsset = nil
            preloadedNextSegment = nil
            isBuffering = false
            staticNoise.stopTuningStatic(fadeOutDuration: 0.2)
            if playStatic && staticSFXEnabled {
                staticNoise.triggerTuningBurst(duration: 0.24, includeClick: true)
            }
            player.pause()
            player.replaceCurrentItem(with: nil)
            demoSynth.start(genre: currentStation.synthGenre)
        }

        updateNowPlayingInfo()
        NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
    }

    func stepStation(delta: Int) {
        let ids = catalog.playableStations.map(\.id)
        let currentID = currentStation.isRadioOff ? nil : currentStation.id
        let nextIdx = BroadcastTimelineEngine.stepStation(ids: ids, currentID: currentID, delta: delta)
        guard nextIdx >= 0, nextIdx < catalog.playableStations.count else { return }
        tuneToStation(catalog.playableStations[nextIdx], playStatic: true)
    }

    func toggleFavorite(_ stationID: String) {
        guard stationID != RadioStation.radioOff.id else { return }
        HapticManager.shared.softTap()
        if favoriteStationIDs.contains(stationID) {
            favoriteStationIDs.remove(stationID)
        } else {
            favoriteStationIDs.insert(stationID)
        }
        updateNowPlayingInfo()
    }

    func isFavorite(_ stationID: String) -> Bool {
        favoriteStationIDs.contains(stationID)
    }

    func playEpisode(_ episode: OnDemandEpisode) {
        saveStationPosition()
        activeTier = .onDemand
        currentEpisode = episode
        activateAudioSessionForPlayback()
        episodeElapsed = 0
        episodeDuration = episode.duration
        isPlaying = true
        currentTrackTitle = episode.title
        currentArtist = "\(episode.showName) • \(episode.host)"
        currentSegmentKind = .talk

        staticFlashCounter += 1
        if staticSFXEnabled {
            staticNoise.triggerDetentClick()
        }
        HapticManager.shared.heavySwitch()

        if let url = episode.localFileURL ?? episode.remoteURL {
            demoSynth.stop()
            stopDualDeckOverlayAndTimers()
            currentSourceStatus = episode.localFileURL != nil ? .localFiles : .remoteStream
            playAVURL(
                url,
                startOffset: 0,
                duration: episode.duration,
                isLooping: false,
                initialVolume: 1.0,
                startContinuousStatic: staticSFXEnabled && !url.isFileURL,
                includeStaticClick: false,
                segment: nil
            )
        } else {
            activePlayingURL = nil
            isBuffering = false
            staticNoise.stopTuningStatic(fadeOutDuration: 0.2)
            player.pause()
            player.replaceCurrentItem(with: nil)
            currentSourceStatus = .builtInDemo
            demoSynth.start(genre: episode.synthGenre)
        }

        updateNowPlayingInfo()
        NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
    }

    func seekEpisode(to seconds: TimeInterval) {
        guard activeTier == .onDemand, let episode = currentEpisode else { return }
        let clamped = max(0, min(seconds, max(episode.duration, episodeDuration)))
        episodeElapsed = clamped
        if player.currentItem != nil {
            let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
            player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        updateNowPlayingInfo()
    }

    func skipEpisode(by delta: TimeInterval) {
        seekEpisode(to: episodeElapsed + delta)
    }

    func allEpisodes() -> [OnDemandEpisode] {
        let custom = libraryManager.customEpisodes
        return custom.isEmpty ? catalog.builtInEpisodes : custom
    }

    func livePreviewSubtitle(for station: RadioStation) -> String {
        if station.isRadioOff {
            return LocalizationManager.t("静音车内广播", "Mute Cabin Audio")
        }
        let library = libraryManager.library(for: station.id)
        let segment = playbackMode == .resume
            ? resumedSegment(for: station, library: library)
            : BroadcastTimelineEngine.currentSegment(for: station, library: library, cadence: djCadence)
        if station.id == currentStation.id && isPlaying {
            return currentArtist.isEmpty || currentArtist == station.name
                ? currentTrackTitle : "\(currentArtist) — \(currentTrackTitle)"
        }
        if !segment.artist.isEmpty && segment.artist != station.name {
            return "\(segment.artist) — \(segment.title)"
        }
        return segment.title
    }

    // MARK: - Audio Session & Remote Commands

    private func activateAudioSessionForPlayback() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setActive(true)
        } catch {
            try? session.setCategory(.playback, mode: .default, options: [])
            try? session.setActive(true)
        }
        UIApplication.shared.beginReceivingRemoteControlEvents()
    }

    private func configureAudioSession() {
        activateAudioSessionForPlayback()

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            guard let info = note.userInfo,
                  let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
            if type == .began {
                self.cancelVolumeRamps()
                self.player.pause()
                self.djOverlayPlayer.pause()
                self.staticNoise.stop()
                self.demoSynth.stop()
            } else if type == .ended {
                if self.isPlaying && !self.currentStation.isRadioOff {
                    self.activateAudioSessionForPlayback()
                    if self.player.currentItem != nil {
                        self.player.play()
                    }
                    if self.djOverlayPlayer.currentItem != nil {
                        self.djOverlayPlayer.play()
                    }
                    if self.player.currentItem == nil && self.djOverlayPlayer.currentItem == nil {
                        self.demoSynth.start(genre: self.currentStation.synthGenre)
                    }
                    self.updateNowPlayingInfo()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            guard let info = note.userInfo,
                  let reasonRaw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw),
                  reason == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in
                self?.pausePlayback()
            }
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        // Ensure Lock Screen & Control Center display Prev / Play-Pause / Next (never 15s skip)
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false
        center.changePlaybackPositionCommand.isEnabled = false

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.isPlaying {
                    self.activateAudioSessionForPlayback()
                    if !self.currentStation.isRadioOff, self.player.currentItem != nil, self.activeTier == .liveRadio {
                        self.tuneToStation(self.currentStation, playStatic: false)
                    } else if self.activeTier == .onDemand, self.player.currentItem != nil {
                        self.isPlaying = true
                        self.player.playImmediately(atRate: 1.0)
                        self.updateNowPlayingInfo()
                        NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
                    } else {
                        self.togglePlayPause()
                    }
                }
            }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPlaying { self.pausePlayback() }
            }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPlaying {
                    self.pausePlayback()
                } else {
                    self.activateAudioSessionForPlayback()
                    if !self.currentStation.isRadioOff, self.activeTier == .liveRadio {
                        self.tuneToStation(self.currentStation, playStatic: false)
                    } else if self.activeTier == .onDemand, self.player.currentItem != nil {
                        self.isPlaying = true
                        self.player.playImmediately(atRate: 1.0)
                        self.updateNowPlayingInfo()
                        NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
                    } else {
                        self.togglePlayPause()
                    }
                }
            }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.handleRemoteStep(delta: 1)
            }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.handleRemoteStep(delta: -1)
            }
            return .success
        }
    }

    private func handleRemoteStep(delta: Int) {
        if activeTier == .onDemand {
            let list = allEpisodes()
            guard !list.isEmpty else { return }
            if let current = currentEpisode, let idx = list.firstIndex(where: { $0.id == current.id }) {
                let nextIdx = (idx + delta + list.count) % list.count
                playEpisode(list[nextIdx])
            } else {
                playEpisode(list[0])
            }
            return
        }

        if steeringWheelMode == .switchStation {
            stepStation(delta: delta)
        } else {
            // Re-tune current station cleanly (advance segment in multi-file mode or refresh)
            tuneToStation(currentStation, playStatic: true)
        }
    }

    // MARK: - AVPlayer & Timeline Loop

    private func playAVURL(
        _ url: URL,
        startOffset: TimeInterval,
        duration: TimeInterval,
        isLooping: Bool,
        initialVolume: Float,
        startContinuousStatic: Bool,
        includeStaticClick: Bool,
        segment: ResolvedBroadcastSegment?
    ) {
        tuningTimeoutTask?.cancel()
        tuningTimeoutTask = nil
        autoCacheTriggerTask?.cancel()
        autoCacheTriggerTask = nil

        playerItemObserver?.invalidate()
        playerItemObserver = nil
        if let periodicTimeObserver {
            player.removeTimeObserver(periodicTimeObserver)
            self.periodicTimeObserver = nil
        }
        if let endOfItemObserver {
            NotificationCenter.default.removeObserver(endOfItemObserver)
            self.endOfItemObserver = nil
        }

        activePlayingURL = url
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 2.5
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true

        let resolvedOffset = BroadcastTimelineEngine.catchUp(
            start: startOffset,
            elapsedMs: 0,
            duration: max(1, duration),
            loop: isLooping
        )
        isBuffering = true
        player.volume = initialVolume
        player.automaticallyWaitsToMinimizeStalling = false
        player.replaceCurrentItem(with: item)

        if startContinuousStatic {
            staticNoise.startContinuousTuningStatic(includeClick: includeStaticClick)
        }

        tuningTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            self?.handleTuningTimeout(expectedURL: url)
        }

        if resolvedOffset > 1.5 {
            let earlyTarget = CMTime(seconds: resolvedOffset, preferredTimescale: 600)
            let tol = CMTime(seconds: 1.0, preferredTimescale: 600)
            item.seek(to: earlyTarget, toleranceBefore: tol, toleranceAfter: tol, completionHandler: nil)
        }

        if let segment {
            attachPrimaryPeriodicObserver(for: item, segment: segment)
        }

        playerItemObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self, observedItem === self.player.currentItem else { return }
                switch observedItem.status {
                case .readyToPlay:
                    if self.isPlaying {
                        self.player.playImmediately(atRate: 1.0)
                        if self.player.timeControlStatus == .playing {
                            self.confirmPrimaryPlaybackStarted()
                        }
                    }
                case .failed:
                    self.tuningTimeoutTask?.cancel()
                    self.tuningTimeoutTask = nil
                    self.isBuffering = false
                    self.staticNoise.stopTuningStatic(fadeOutDuration: 0.25)
                    self.fallbackAfterNetworkFailure(failedURL: url)
                default:
                    break
                }
            }
        }

        endOfItemObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                if self.activeTier == .liveRadio && !self.currentStation.isRadioOff {
                    // If DJ voice-over deck is already speaking across the song's tail, let the overlay finish naturally.
                    if self.activeOverlaySegment != nil {
                        self.player.pause()
                        self.player.replaceCurrentItem(with: nil)
                        return
                    }
                    self.advanceFromPrimaryEnd()
                } else if self.activeTier == .onDemand {
                    self.handleRemoteStep(delta: 1)
                }
            }
        }
    }

    private func confirmPrimaryPlaybackStarted() {
        tuningTimeoutTask?.cancel()
        tuningTimeoutTask = nil

        if isBuffering {
            isBuffering = false
            staticNoise.stopTuningStatic(fadeOutDuration: 0.28)
        } else {
            staticNoise.stopTuningStatic(fadeOutDuration: 0.22)
        }

        if activeTier == .liveRadio, !currentStation.isRadioOff, libraryManager.autoCacheEnabled {
            let stationID = currentStation.id
            let scheduleIdx = activeScheduleIndex
            autoCacheTriggerTask?.cancel()
            autoCacheTriggerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                guard !Task.isCancelled, let self,
                      self.isPlaying,
                      self.activeTier == .liveRadio,
                      self.currentStation.id == stationID else {
                    return
                }
                let lib = self.libraryManager.library(for: stationID)
                let upcoming = BroadcastTimelineEngine.upcomingSegments(
                    for: self.currentStation,
                    library: lib,
                    cadence: self.djCadence,
                    fromIndex: scheduleIdx,
                    count: 4
                )
                let priorityClips = upcoming.compactMap(\.clip)
                self.libraryManager.scheduleAutoCache(for: stationID, priorityClips: priorityClips)
            }
        }
    }

    private func handleTuningTimeout(expectedURL: URL) {
        guard isPlaying,
              isBuffering,
              activePlayingURL == expectedURL,
              !currentStation.isRadioOff else {
            return
        }
        isBuffering = false
        staticNoise.stopTuningStatic(fadeOutDuration: 0.28)
        playerItemObserver?.invalidate()
        playerItemObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        activePlayingURL = nil

        if activeTier == .onDemand, let ep = currentEpisode {
            currentSourceStatus = .builtInDemo
            demoSynth.start(genre: ep.synthGenre)
        } else {
            currentSourceStatus = .builtInDemo
            demoSynth.start(genre: currentStation.synthGenre)
        }
        updateNowPlayingInfo()
        NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
    }

    private func fallbackAfterNetworkFailure(failedURL: URL) {
        guard isPlaying, !currentStation.isRadioOff else { return }
        if activeTier == .liveRadio,
           libraryManager.useGTAMusicFunSource,
           !failedURL.isFileURL,
           let fallbackURL = currentStation.defaultStreamURL,
           failedURL != fallbackURL {
            let offset = BroadcastTimelineEngine.liveOffset(duration: max(currentStation.duration, 1))
            playAVURL(
                fallbackURL,
                startOffset: offset,
                duration: currentStation.duration,
                isLooping: true,
                initialVolume: 1.0,
                startContinuousStatic: staticSFXEnabled,
                includeStaticClick: false,
                segment: activeSegment
            )
        } else {
            activePlayingURL = nil
            demoSynth.start(genre: currentStation.synthGenre)
            currentSourceStatus = .builtInDemo
            updateNowPlayingInfo()
            NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
        }
    }

    private func advanceFromPrimaryEnd() {
        let library = libraryManager.library(for: currentStation.id)
        if let preloadedNextSegment {
            startLiveSegment(preloadedNextSegment, library: library, playStatic: false, initialVolume: 1.0)
            return
        }
        if let idx = activeScheduleIndex,
           let nextSeg = BroadcastTimelineEngine.segment(for: currentStation, library: library, cadence: djCadence, atIndex: idx + 1) {
            startLiveSegment(nextSeg, library: library, playStatic: false, initialVolume: 1.0)
            return
        }
        tuneToStation(currentStation, playStatic: false)
    }

    private func attachPrimaryPeriodicObserver(for item: AVPlayerItem, segment: ResolvedBroadcastSegment) {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        periodicTimeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] currentTime in
            Task { @MainActor [weak self] in
                guard let self,
                      self.isPlaying,
                      self.activeTier == .liveRadio,
                      self.player.currentItem === item,
                      item.status == .readyToPlay else {
                    return
                }

                if self.isBuffering && (self.player.timeControlStatus == .playing || self.player.rate > 0) {
                    self.confirmPrimaryPlaybackStarted()
                }

                guard self.djVoiceOverMixEnabled,
                      !self.overlapTriggeredForCurrentSegment,
                      !segment.isContinuousRecording else {
                    return
                }

                let itemDur = CMTimeGetSeconds(item.duration)
                let totalDur = (itemDur.isFinite && itemDur > 5) ? itemDur : segment.segmentDuration
                let elapsed = CMTimeGetSeconds(currentTime)
                guard elapsed.isFinite, elapsed >= 0, totalDur > 1 else { return }

                let remaining = totalDur - elapsed
                let nextSeg = self.preloadedNextSegment ?? {
                    guard let idx = segment.scheduleIndex else { return nil }
                    let lib = self.libraryManager.library(for: self.currentStation.id)
                    return BroadcastTimelineEngine.segment(
                        for: self.currentStation,
                        library: lib,
                        cadence: self.djCadence,
                        atIndex: idx + 1
                    )
                }()
                guard let nextSeg,
                      let nextURL = nextSeg.clip?.localURL ?? nextSeg.clip?.remoteURL,
                      let cue = BroadcastTimelineEngine.mixCue(current: segment, next: nextSeg),
                      remaining <= cue.triggerBeforeEndSeconds,
                      remaining > 0.35 else {
                    return
                }

                self.overlapTriggeredForCurrentSegment = true
                switch cue.style {
                case .songIntoDJVoiceOver:
                    self.rampVolume(of: self.player, to: cue.duckVolume, duration: cue.fadeDuration)
                    self.startOverlayDeck(nextSeg, url: nextURL, initialVolume: 1.0, isMusicBed: false)
                    let tailFadeDelay = max(0.4, remaining - 2.0)
                    let fadeDuration = min(2.0, max(0.6, remaining - 0.25))
                    self.overlayDuckTriggerTask?.cancel()
                    self.overlayDuckTriggerTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: UInt64(tailFadeDelay * 1_000_000_000))
                        guard !Task.isCancelled, let self, self.player.currentItem === item else { return }
                        self.rampVolume(of: self.player, to: 0.0, duration: fadeDuration)
                    }

                case .djIntroIntoSong:
                    self.startOverlayDeck(nextSeg, url: nextURL, initialVolume: 0.0, isMusicBed: true)
                    self.rampVolume(of: self.djOverlayPlayer, to: cue.duckVolume, duration: 0.7)

                case .musicCrossfade:
                    self.rampVolume(of: self.player, to: 0.0, duration: min(cue.fadeDuration, max(0.8, remaining - 0.15)))
                }
            }
        }
    }

    private func startOverlayDeck(_ segment: ResolvedBroadcastSegment, url: URL, initialVolume: Float, isMusicBed: Bool) {
        cleanupOverlayObservers()
        activeOverlaySegment = segment
        isPrimaryPlayingMusicBedForOverlay = isMusicBed

        let overlayItem = AVPlayerItem(url: url)
        overlayItem.preferredForwardBufferDuration = 2.0
        djOverlayPlayer.volume = initialVolume
        djOverlayPlayer.replaceCurrentItem(with: overlayItem)

        overlayItemObserver = overlayItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor [weak self] in
                guard let self, observed === self.djOverlayPlayer.currentItem else { return }
                if observed.status == .readyToPlay, self.isPlaying {
                    self.djOverlayPlayer.playImmediately(atRate: 1.0)
                    if !isMusicBed {
                        self.activeSegment = segment
                        self.activeScheduleIndex = segment.scheduleIndex
                        self.currentTrackTitle = segment.title
                        self.currentArtist = segment.artist
                        self.currentSegmentKind = segment.kind
                        self.updateNowPlayingInfo()
                        NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
                    }
                } else if observed.status == .failed {
                    self.cleanupOverlayObservers()
                    self.djOverlayPlayer.pause()
                    self.djOverlayPlayer.replaceCurrentItem(with: nil)
                    self.activeOverlaySegment = nil
                }
            }
        }

        if !isMusicBed, let djIndex = segment.scheduleIndex {
            let lib = libraryManager.library(for: currentStation.id)
            let afterDJSeg = BroadcastTimelineEngine.segment(
                for: currentStation,
                library: lib,
                cadence: djCadence,
                atIndex: djIndex + 1
            )
            var startedSongUnderDJ = false
            let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
            overlayTimeObserver = djOverlayPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] t in
                Task { @MainActor [weak self] in
                    guard let self,
                          !startedSongUnderDJ,
                          self.isPlaying,
                          self.djVoiceOverMixEnabled,
                          self.djOverlayPlayer.currentItem === overlayItem,
                          overlayItem.status == .readyToPlay,
                          let afterDJSeg,
                          let cue = BroadcastTimelineEngine.mixCue(current: segment, next: afterDJSeg),
                          cue.style == .djIntroIntoSong,
                          let songURL = afterDJSeg.clip?.localURL ?? afterDJSeg.clip?.remoteURL else {
                        return
                    }
                    let dur = CMTimeGetSeconds(overlayItem.duration)
                    let totalDur = (dur.isFinite && dur > 2) ? dur : segment.segmentDuration
                    let elapsed = CMTimeGetSeconds(t)
                    guard elapsed.isFinite, totalDur > 1 else { return }
                    let rem = totalDur - elapsed
                    if rem <= cue.triggerBeforeEndSeconds && rem > 0.35 {
                        startedSongUnderDJ = true
                        self.isPrimaryPlayingMusicBedForOverlay = true
                        self.activeSegment = afterDJSeg
                        self.activeScheduleIndex = afterDJSeg.scheduleIndex
                        self.overlapTriggeredForCurrentSegment = false
                        self.currentTrackTitle = afterDJSeg.title
                        self.currentArtist = afterDJSeg.artist
                        self.currentSegmentKind = afterDJSeg.kind
                        self.playAVURL(
                            songURL,
                            startOffset: 0,
                            duration: afterDJSeg.segmentDuration,
                            isLooping: false,
                            initialVolume: 0.0,
                            startContinuousStatic: false,
                            includeStaticClick: false,
                            segment: afterDJSeg
                        )
                        self.rampVolume(of: self.player, to: cue.duckVolume, duration: 0.65)
                        self.prewarmNextClip(for: self.currentStation, library: lib, fromIndex: afterDJSeg.scheduleIndex)
                        self.updateNowPlayingInfo()
                        NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
                    }
                }
            }
        }

        overlayEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: overlayItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                let wasMusicBed = self.isPrimaryPlayingMusicBedForOverlay
                self.cleanupOverlayObservers()
                self.djOverlayPlayer.pause()
                self.djOverlayPlayer.replaceCurrentItem(with: nil)
                self.activeOverlaySegment = nil

                if wasMusicBed && !isMusicBed {
                    // DJ finished speaking over incoming song on primary deck -> swell song smoothly to 1.0!
                    self.isPrimaryPlayingMusicBedForOverlay = false
                    self.rampVolume(of: self.player, to: 1.0, duration: 0.85)
                } else if !isMusicBed {
                    // DJ finished speaking and no song pre-started underneath -> start next segment cleanly.
                    let lib = self.libraryManager.library(for: self.currentStation.id)
                    if let idx = segment.scheduleIndex,
                       let nextSeg = BroadcastTimelineEngine.segment(
                           for: self.currentStation,
                           library: lib,
                           cadence: self.djCadence,
                           atIndex: idx + 1
                       ) {
                        self.startLiveSegment(nextSeg, library: lib, playStatic: false, initialVolume: 1.0)
                    } else {
                        self.tuneToStation(self.currentStation, playStatic: false)
                    }
                }
            }
        }
    }

    private func rampVolume(of targetPlayer: AVPlayer, to targetVolume: Float, duration: TimeInterval) {
        let key = ObjectIdentifier(targetPlayer)
        volumeRampTimers[key]?.invalidate()
        volumeRampTimers.removeValue(forKey: key)

        let startVolume = targetPlayer.volume
        let delta = targetVolume - startVolume
        guard abs(delta) > 0.01, duration > 0.04 else {
            targetPlayer.volume = targetVolume
            return
        }

        let steps = max(4, Int(duration / 0.04))
        var currentStep = 0
        let timer = Timer.scheduledTimer(withTimeInterval: duration / Double(steps), repeats: true) { [weak self, weak targetPlayer] t in
            Task { @MainActor [weak self] in
                guard let targetPlayer else {
                    t.invalidate()
                    return
                }
                currentStep += 1
                let progress = min(1.0, Float(currentStep) / Float(steps))
                targetPlayer.volume = startVolume + delta * progress
                if currentStep >= steps {
                    t.invalidate()
                    self?.volumeRampTimers.removeValue(forKey: key)
                }
            }
        }
        volumeRampTimers[key] = timer
    }

    private func cancelVolumeRamps() {
        for timer in volumeRampTimers.values {
            timer.invalidate()
        }
        volumeRampTimers.removeAll()
    }

    private func cleanupOverlayObservers() {
        overlayItemObserver?.invalidate()
        overlayItemObserver = nil
        if let overlayTimeObserver {
            djOverlayPlayer.removeTimeObserver(overlayTimeObserver)
            self.overlayTimeObserver = nil
        }
        if let overlayEndObserver {
            NotificationCenter.default.removeObserver(overlayEndObserver)
            self.overlayEndObserver = nil
        }
    }

    private func stopDualDeckOverlayAndTimers() {
        tuningTimeoutTask?.cancel()
        tuningTimeoutTask = nil
        autoCacheTriggerTask?.cancel()
        autoCacheTriggerTask = nil
        overlayDuckTriggerTask?.cancel()
        overlayDuckTriggerTask = nil
        cancelVolumeRamps()
        cleanupOverlayObservers()
        djOverlayPlayer.pause()
        djOverlayPlayer.replaceCurrentItem(with: nil)
        activeOverlaySegment = nil
        overlapTriggeredForCurrentSegment = false
        isPrimaryPlayingMusicBedForOverlay = false
    }

    private func prewarmNextClip(for station: RadioStation, library: StationAudioLibrary?, fromIndex: Int?) {
        let nextSeg: ResolvedBroadcastSegment? = {
            if let fromIndex {
                return BroadcastTimelineEngine.segment(for: station, library: library, cadence: djCadence, atIndex: fromIndex + 1)
            }
            return BroadcastTimelineEngine.nextSegment(for: station, library: library, cadence: djCadence)
        }()
        preloadedNextSegment = nextSeg
        guard let url = nextSeg?.clip?.localURL ?? nextSeg?.clip?.remoteURL,
              !url.isFileURL else {
            prewarmedAsset = nil
            return
        }
        let asset = AVURLAsset(url: url)
        prewarmedAsset = asset
        Task.detached(priority: .utility) {
            _ = try? await asset.load(.isPlayable)
        }
    }

    private func stopAllAudio() {
        stopDualDeckOverlayAndTimers()
        playerItemObserver?.invalidate()
        playerItemObserver = nil
        if let periodicTimeObserver {
            player.removeTimeObserver(periodicTimeObserver)
            self.periodicTimeObserver = nil
        }
        if let endOfItemObserver {
            NotificationCenter.default.removeObserver(endOfItemObserver)
            self.endOfItemObserver = nil
        }
        activePlayingURL = nil
        prewarmedAsset = nil
        preloadedNextSegment = nil
        activeScheduleIndex = nil
        isBuffering = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        player.volume = 1.0
        djOverlayPlayer.volume = 1.0
        demoSynth.stop()
        staticNoise.stop()
    }

    private func refreshMetadataPreviewOnly() {
        guard !currentStation.isRadioOff else { return }
        let library = libraryManager.library(for: currentStation.id)
        let segment = playbackMode == .resume
            ? resumedSegment(for: currentStation, library: library)
            : BroadcastTimelineEngine.currentSegment(for: currentStation, library: library, cadence: djCadence)
        currentTrackTitle = segment.title
        currentArtist = segment.artist
        currentSegmentKind = segment.kind
        currentSourceStatus = library?.sourceStatus ?? .builtInDemo
    }

    private func startTimelineTicker() {
        timelineTimer?.invalidate()
        timelineTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickTimeline()
            }
        }
    }

    private func tickTimeline() {
        guard isPlaying else { return }

        if activeTier == .onDemand, let ep = currentEpisode {
            if player.currentItem != nil {
                let sec = CMTimeGetSeconds(player.currentTime())
                if sec.isFinite && sec >= 0 {
                    episodeElapsed = sec
                }
            } else {
                episodeElapsed = min(ep.duration, episodeElapsed + 1.0)
            }
            return
        }

        guard !currentStation.isRadioOff else { return }
        if playbackMode == .resume,
           activeSegment?.clip?.remoteURL?.pathExtension.lowercased() != "m3u8" {
            if Date().timeIntervalSince(lastPositionSaveAt) >= 5 { saveStationPosition() }
            if let segment = activeSegment {
                var title = segment.title
                var artist = segment.artist
                var kind = segment.kind
                if segment.isContinuousRecording {
                    let elapsed = CMTimeGetSeconds(player.currentTime())
                    if elapsed.isFinite, elapsed >= 0,
                       let track = BroadcastTimelineEngine.trackAt(currentStation.timedTracks, time: elapsed) {
                        let parsed = track.parsedArtistAndTrack
                        title = parsed.track
                        artist = parsed.artist.isEmpty ? currentStation.name : parsed.artist
                        kind = track.isCommercialOrBreak ? .ad : (currentStation.isTalk ? .talk : .music)
                    }
                } else if segment.clip == nil {
                    let demoPosition = segment.offsetInSegment + Date().timeIntervalSince(currentClipStartedAt)
                    let currentDemo = BroadcastTimelineEngine.currentSegment(
                        for: currentStation,
                        library: nil,
                        cadence: djCadence,
                        now: Date(timeIntervalSince1970: demoPosition)
                    )
                    title = currentDemo.title
                    artist = currentDemo.artist
                    kind = currentDemo.kind
                }
                if title != currentTrackTitle || artist != currentArtist || kind != currentSegmentKind {
                    currentTrackTitle = title
                    currentArtist = artist
                    currentSegmentKind = kind
                    updateNowPlayingInfo()
                    NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
                }
            }
            return
        }
        let library = libraryManager.library(for: currentStation.id)
        let latest = BroadcastTimelineEngine.currentSegment(for: currentStation, library: library, cadence: djCadence)

        if latest.title != currentTrackTitle || latest.artist != currentArtist || latest.kind != currentSegmentKind {
            currentTrackTitle = latest.title
            currentArtist = latest.artist
            currentSegmentKind = latest.kind
            updateNowPlayingInfo()
            NotificationCenter.default.post(name: .gta6RadioStateDidChange, object: nil)
        }
    }

    func refreshNowPlayingOnBackground() {
        guard isPlaying else { return }
        saveStationPosition()
        activateAudioSessionForPlayback()
        updateNowPlayingInfo()
    }

    private func updateNowPlayingInfo() {
        let center = MPNowPlayingInfoCenter.default()
        if isRadioMuted && activeTier == .liveRadio {
            center.playbackState = .stopped
        } else {
            center.playbackState = isPlaying ? .playing : .paused
        }

        var info: [String: Any] = [
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]

        if activeTier == .onDemand, let ep = currentEpisode {
            let itemSeconds = player.currentItem.map { CMTimeGetSeconds($0.duration) } ?? .nan
            let resolvedDuration = (itemSeconds.isFinite && itemSeconds > 1) ? itemSeconds : ep.duration
            info[MPMediaItemPropertyTitle] = ep.title
            info[MPMediaItemPropertyArtist] = "\(ep.showName) • \(ep.host)"
            info[MPMediaItemPropertyAlbumTitle] = "Vice Radio • \(ep.showName)"
            info[MPMediaItemPropertyPlaybackDuration] = resolvedDuration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = episodeElapsed
            info[MPNowPlayingInfoPropertyIsLiveStream] = false
            if let artwork = CarPlayArtworkRenderer.shared.nowPlayingArtwork(forEpisode: ep) {
                info[MPMediaItemPropertyArtwork] = artwork
            }
        } else {
            info[MPMediaItemPropertyTitle] = currentTrackTitle
            info[MPMediaItemPropertyArtist] = isRadioMuted
                ? "Leonida Radio"
                : "\(currentStation.name) (\(currentStation.frequency)) • \(currentArtist)"
            info[MPMediaItemPropertyAlbumTitle] = isRadioMuted ? "Vice Radio" : currentStation.name
            info[MPNowPlayingInfoPropertyIsLiveStream] = playbackMode == .live
                || activeSegment?.clip?.remoteURL?.pathExtension.lowercased() == "m3u8"
            if let artwork = CarPlayArtworkRenderer.shared.nowPlayingArtwork(for: currentStation) {
                info[MPMediaItemPropertyArtwork] = artwork
            }
        }
        center.nowPlayingInfo = info
    }
}
