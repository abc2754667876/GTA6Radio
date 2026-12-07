import Foundation

struct ResolvedBroadcastSegment: Sendable {
    let clip: AudioClip?
    let title: String
    let artist: String
    let kind: BroadcastSegmentKind
    let offsetInSegment: TimeInterval
    let segmentDuration: TimeInterval
    let isContinuousRecording: Bool
    let scheduleIndex: Int?

    init(
        clip: AudioClip?,
        title: String,
        artist: String,
        kind: BroadcastSegmentKind,
        offsetInSegment: TimeInterval,
        segmentDuration: TimeInterval,
        isContinuousRecording: Bool,
        scheduleIndex: Int? = nil
    ) {
        self.clip = clip
        self.title = title
        self.artist = artist
        self.kind = kind
        self.offsetInSegment = offsetInSegment
        self.segmentDuration = segmentDuration
        self.isContinuousRecording = isContinuousRecording
        self.scheduleIndex = scheduleIndex
    }
}

struct RadioMixCue: Equatable, Sendable {
    enum Style: Equatable, Sendable {
        case songIntoDJVoiceOver
        case djIntroIntoSong
        case musicCrossfade
    }

    let style: Style
    let triggerBeforeEndSeconds: TimeInterval
    let duckVolume: Float
    let fadeDuration: TimeInterval
}

enum BroadcastTimelineEngine {
    /// Deterministic Unix-anchored offset for continuous station recordings (matches gtamusic.fun shared live clock).
    static func liveOffset(duration: TimeInterval, now: Date = Date()) -> TimeInterval {
        guard duration.isFinite, duration > 0 else { return 0 }
        let t = now.timeIntervalSince1970.truncatingRemainder(dividingBy: duration)
        return t >= 0 ? t : t + duration
    }

    /// Adjusts start offset after buffering latency, wrapping continuous streams or clamping finite clips.
    static func catchUp(start: TimeInterval, elapsedMs: Double, duration: TimeInterval, loop: Bool) -> TimeInterval {
        let t = max(0, start + max(0, elapsedMs) / 1000.0)
        guard duration.isFinite, duration > 0 else { return t }
        if loop {
            return t.truncatingRemainder(dividingBy: duration)
        }
        return min(t, duration)
    }

    /// Binary search for the active timed track at `time` seconds in a continuous station recording.
    static func trackAt(_ tracks: [TimedTrack], time: TimeInterval) -> TimedTrack? {
        guard !tracks.isEmpty else { return nil }
        var lo = 0
        var hi = tracks.count - 1
        var found: TimedTrack?
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if tracks[mid].t <= time {
                found = tracks[mid]
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return found
    }

    /// Steps across playable station IDs (skipping Radio Off), wrapping around at both ends.
    static func stepStation(ids: [String], currentID: String?, delta: Int) -> Int {
        let count = ids.count
        guard count > 0 else { return -1 }
        guard let currentID, let idx = ids.firstIndex(of: currentID) else {
            return delta >= 0 ? 0 : count - 1
        }
        return (((idx + delta) % count) + count) % count
    }

    /// Resolves what should be playing right now on `station` given its library and DJ interleaving cadence.
    static func currentSegment(
        for station: RadioStation,
        library: StationAudioLibrary?,
        cadence: DJCadence,
        now: Date = Date()
    ) -> ResolvedBroadcastSegment {
        guard !station.isRadioOff else {
            return ResolvedBroadcastSegment(
                clip: nil,
                title: "Radio Off",
                artist: "",
                kind: .off,
                offsetInSegment: 0,
                segmentDuration: 0,
                isContinuousRecording: false
            )
        }

        // 1. Continuous recording (gtamusic.fun single-file format or long >20m mix)
        if let continuous = library?.continuous {
            let totalDuration = continuous.duration > 0 ? continuous.duration : max(station.duration, 1800)
            let offset = liveOffset(duration: totalDuration, now: now)
            if let track = trackAt(station.timedTracks, time: offset) {
                let parsed = track.parsedArtistAndTrack
                let kind: BroadcastSegmentKind = track.isCommercialOrBreak ? .ad : (station.isTalk ? .talk : .music)
                return ResolvedBroadcastSegment(
                    clip: continuous,
                    title: parsed.track,
                    artist: parsed.artist.isEmpty ? station.name : parsed.artist,
                    kind: kind,
                    offsetInSegment: offset,
                    segmentDuration: totalDuration,
                    isContinuousRecording: true
                )
            }
            return ResolvedBroadcastSegment(
                clip: continuous,
                title: continuous.title,
                artist: continuous.artist.isEmpty ? station.name : continuous.artist,
                kind: station.isTalk ? .talk : .music,
                offsetInSegment: offset,
                segmentDuration: totalDuration,
                isContinuousRecording: true
            )
        }

        // 2. Multi-file GTA dynamic director (tracks + dj + ads + idents + news)
        if let library, !library.isEmpty {
            let cached = cachedSchedule(for: station, library: library, cadence: cadence)
            if cached.totalDuration > 0 {
                let cursor = liveOffset(duration: cached.totalDuration, now: now)
                let idx = scheduleIndex(cumulativeEndTimes: cached.cumulativeEndTimes, offset: cursor)
                if idx < cached.clips.count {
                    let clip = cached.clips[idx]
                    let segStart = idx == 0 ? 0.0 : cached.cumulativeEndTimes[idx - 1]
                    let dur = max(1.0, clip.duration)
                    return ResolvedBroadcastSegment(
                        clip: clip,
                        title: clip.title,
                        artist: clip.artist.isEmpty ? station.name : clip.artist,
                        kind: clip.kind,
                        offsetInSegment: max(0.0, cursor - segStart),
                        segmentDuration: dur,
                        isContinuousRecording: false,
                        scheduleIndex: idx
                    )
                }
            }
        }

        // 3. Built-in demo mode synced to real GTA VI tracklist timeline
        let demoDuration = station.duration > 0 ? station.duration : 3600
        let offset = liveOffset(duration: demoDuration, now: now)
        if let track = trackAt(station.timedTracks, time: offset) {
            let parsed = track.parsedArtistAndTrack
            return ResolvedBroadcastSegment(
                clip: nil,
                title: parsed.track,
                artist: parsed.artist.isEmpty ? station.name : parsed.artist,
                kind: .demo,
                offsetInSegment: offset,
                segmentDuration: demoDuration,
                isContinuousRecording: false
            )
        }

        if !station.songList.isEmpty {
            let slotLength: TimeInterval = 210
            let index = Int(now.timeIntervalSince1970 / slotLength) % station.songList.count
            let entry = TimedTrack(t: 0, title: station.songList[index])
            let parsed = entry.parsedArtistAndTrack
            return ResolvedBroadcastSegment(
                clip: nil,
                title: parsed.track,
                artist: parsed.artist.isEmpty ? station.name : parsed.artist,
                kind: .demo,
                offsetInSegment: now.timeIntervalSince1970.truncatingRemainder(dividingBy: slotLength),
                segmentDuration: slotLength,
                isContinuousRecording: false
            )
        }

        return ResolvedBroadcastSegment(
            clip: nil,
            title: station.isTalk ? "Live Broadcast" : station.genre,
            artist: station.hosts.isEmpty ? station.name : station.hosts,
            kind: .demo,
            offsetInSegment: 0,
            segmentDuration: 240,
            isContinuousRecording: false
        )
    }

    /// Returns the immediately following segment in the station's cached broadcast schedule (for short-tail skip / pre-warm).
    static func nextSegment(
        for station: RadioStation,
        library: StationAudioLibrary?,
        cadence: DJCadence,
        now: Date = Date()
    ) -> ResolvedBroadcastSegment? {
        guard !station.isRadioOff, let library, !library.isEmpty, library.continuous == nil else {
            return nil
        }
        let cached = cachedSchedule(for: station, library: library, cadence: cadence)
        guard cached.clips.count > 1, cached.totalDuration > 0 else { return nil }
        let cursor = liveOffset(duration: cached.totalDuration, now: now)
        let idx = scheduleIndex(cumulativeEndTimes: cached.cumulativeEndTimes, offset: cursor)
        let nextIdx = (idx + 1) % cached.clips.count
        let clip = cached.clips[nextIdx]
        return ResolvedBroadcastSegment(
            clip: clip,
            title: clip.title,
            artist: clip.artist.isEmpty ? station.name : clip.artist,
            kind: clip.kind,
            offsetInSegment: 0,
            segmentDuration: max(1.0, clip.duration),
            isContinuousRecording: false,
            scheduleIndex: nextIdx
        )
    }

    /// Resolves a deterministic segment at an explicit schedule index (wrapping cleanly around the broadcast loop).
    static func segment(
        for station: RadioStation,
        library: StationAudioLibrary?,
        cadence: DJCadence,
        atIndex index: Int
    ) -> ResolvedBroadcastSegment? {
        guard !station.isRadioOff, let library, !library.isEmpty, library.continuous == nil else {
            return nil
        }
        let cached = cachedSchedule(for: station, library: library, cadence: cadence)
        guard !cached.clips.isEmpty else { return nil }
        let count = cached.clips.count
        let wrapped = ((index % count) + count) % count
        let clip = cached.clips[wrapped]
        return ResolvedBroadcastSegment(
            clip: clip,
            title: clip.title,
            artist: clip.artist.isEmpty ? station.name : clip.artist,
            kind: clip.kind,
            offsetInSegment: 0,
            segmentDuration: max(1.0, clip.duration),
            isContinuousRecording: false,
            scheduleIndex: wrapped
        )
    }

    /// The first playable point in a station's prerecorded cycle.
    static func firstSegment(
        for station: RadioStation,
        library: StationAudioLibrary?,
        cadence: DJCadence
    ) -> ResolvedBroadcastSegment {
        if let continuous = library?.continuous {
            return continuousSegment(for: station, clip: continuous, offset: 0)
        }
        if let first = segment(for: station, library: library, cadence: cadence, atIndex: 0) {
            return first
        }
        return currentSegment(for: station, library: library, cadence: cadence, now: Date(timeIntervalSince1970: 0))
    }

    static func continuousSegment(
        for station: RadioStation,
        clip: AudioClip,
        offset: TimeInterval
    ) -> ResolvedBroadcastSegment {
        let duration = clip.duration > 0 ? clip.duration : max(station.duration, 1800)
        let position = max(0, min(offset, duration))
        if let track = trackAt(station.timedTracks, time: position) {
            let parsed = track.parsedArtistAndTrack
            return ResolvedBroadcastSegment(
                clip: clip,
                title: parsed.track,
                artist: parsed.artist.isEmpty ? station.name : parsed.artist,
                kind: track.isCommercialOrBreak ? .ad : (station.isTalk ? .talk : .music),
                offsetInSegment: position,
                segmentDuration: duration,
                isContinuousRecording: true
            )
        }
        return ResolvedBroadcastSegment(
            clip: clip,
            title: clip.title,
            artist: clip.artist.isEmpty ? station.name : clip.artist,
            kind: station.isTalk ? .talk : .music,
            offsetInSegment: position,
            segmentDuration: duration,
            isContinuousRecording: true
        )
    }

    /// Returns up to `count` upcoming scheduled segments starting from `index` (used for pre-warming & priority auto-caching).
    static func upcomingSegments(
        for station: RadioStation,
        library: StationAudioLibrary?,
        cadence: DJCadence,
        fromIndex index: Int?,
        count: Int
    ) -> [ResolvedBroadcastSegment] {
        guard count > 0, !station.isRadioOff, let library, !library.isEmpty else { return [] }
        if library.continuous != nil {
            return [currentSegment(for: station, library: library, cadence: cadence)]
        }
        let cached = cachedSchedule(for: station, library: library, cadence: cadence)
        guard !cached.clips.isEmpty else { return [] }
        let baseIdx = index ?? {
            let cursor = liveOffset(duration: max(1.0, cached.totalDuration))
            return scheduleIndex(cumulativeEndTimes: cached.cumulativeEndTimes, offset: cursor)
        }()
        let limit = min(count, cached.clips.count)
        return (0..<limit).compactMap { offset in
            segment(for: station, library: library, cadence: cadence, atIndex: baseIdx + offset)
        }
    }

    /// Determines whether `current` and `next` should blend with authentic GTA RAGE-style dual-deck voice-over ducking.
    static func mixCue(
        current: ResolvedBroadcastSegment,
        next: ResolvedBroadcastSegment?
    ) -> RadioMixCue? {
        guard !current.isContinuousRecording,
              let next,
              !next.isContinuousRecording else {
            return nil
        }

        // Song -> DJ talk-over / Ident: duck music bed while DJ speaks over the song's outro
        if current.kind == .music && (next.kind == .dj || next.kind == .ident) && current.segmentDuration >= 30 {
            let lead = min(max(4.5, next.segmentDuration * 0.65), min(10.0, current.segmentDuration * 0.14))
            return RadioMixCue(
                style: .songIntoDJVoiceOver,
                triggerBeforeEndSeconds: lead,
                duckVolume: 0.34,
                fadeDuration: 0.85
            )
        }

        // DJ Intro / Ident -> Song ("hitting the post"): sneak song intro under DJ tail, swell to 1.0 when DJ finishes
        if (current.kind == .dj || current.kind == .ident) && next.kind == .music && current.segmentDuration >= 3.0 {
            let rawLead = min(max(2.2, current.segmentDuration * 0.45), 5.5)
            let clampedLead = min(rawLead, max(0.8, current.segmentDuration - 1.2))
            return RadioMixCue(
                style: .djIntroIntoSong,
                triggerBeforeEndSeconds: clampedLead,
                duckVolume: 0.34,
                fadeDuration: 0.80
            )
        }

        // Song -> Song: tight 2.5s club-style tail blend
        if current.kind == .music && next.kind == .music && current.segmentDuration >= 30 {
            return RadioMixCue(
                style: .musicCrossfade,
                triggerBeforeEndSeconds: 2.5,
                duckVolume: 0.0,
                fadeDuration: 2.2
            )
        }

        return nil
    }

    /// Builds a deterministic, seeded RAGE-style broadcast cycle interleaving Idents, song-matched DJ Intros & Outros, Tracks, DJ Into Ads + Commercials, and News.
    static func buildDynamicSchedule(
        for station: RadioStation,
        library: StationAudioLibrary,
        cadence: DJCadence
    ) -> [AudioClip] {
        var rng = SeededGenerator(seed: stableSeed(for: station.id))

        let tracks = deterministicShuffle(library.tracks, using: &rng)
        let allDJs = deterministicShuffle(library.djClips, using: &rng)
        let allAds = deterministicShuffle(library.ads, using: &rng)
        let idents = deterministicShuffle(library.idents, using: &rng)
        let news = deterministicShuffle(library.news, using: &rng)

        if tracks.isEmpty {
            let combined = allDJs + allAds + idents + news
            return combined.isEmpty ? library.allClips : combined
        }
        if cadence == .musicOnly {
            return tracks
        }

        // Partition DJ clips into song-specific Intros/Outros vs general DJ banter/talk
        let songSpecificIntros = allDJs.filter { $0.title.lowercased().hasPrefix("dj intro - ") }
        let songSpecificOutros = allDJs.filter { $0.title.lowercased().hasPrefix("dj outro - ") }
        let generalDJs = allDJs.filter {
            let lower = $0.title.lowercased()
            return !lower.hasPrefix("dj intro - ") && !lower.hasPrefix("dj outro - ")
        }
        let fallbackDJs = generalDJs.isEmpty ? allDJs : generalDJs

        // Partition ad clips into DJ Into Ads lead-ins vs actual commercials
        let intoAdClips = allAds.filter { isIntoAdsClip($0) }
        let commercialClips = allAds.filter { !isIntoAdsClip($0) }

        var schedule: [AudioClip] = []
        var djIdx = 0
        var intoAdIdx = 0
        var adIdx = 0
        var identIdx = 0
        var newsIdx = 0

        let djEvery = cadence == .frequent ? 1 : 2
        let adEvery = cadence == .frequent ? 2 : 3
        let identEvery = cadence == .frequent ? 3 : 4
        let newsEvery = cadence == .frequent ? 4 : 6

        for (i, track) in tracks.enumerated() {
            if !idents.isEmpty && i % identEvery == 0 {
                schedule.append(idents[identIdx % idents.count])
                identIdx += 1
            }

            if let matchingIntro = matchingDJClip(for: track, from: songSpecificIntros) {
                schedule.append(matchingIntro)
            } else if !fallbackDJs.isEmpty && i % djEvery == 0 {
                schedule.append(fallbackDJs[djIdx % fallbackDJs.count])
                djIdx += 1
            }

            schedule.append(track)

            if let matchingOutro = matchingDJClip(for: track, from: songSpecificOutros) {
                schedule.append(matchingOutro)
            }

            if !commercialClips.isEmpty && (i + 1) % adEvery == 0 {
                if !intoAdClips.isEmpty {
                    schedule.append(intoAdClips[intoAdIdx % intoAdClips.count])
                    intoAdIdx += 1
                }
                schedule.append(commercialClips[adIdx % commercialClips.count])
                adIdx += 1
                if cadence == .frequent && commercialClips.count > 1 {
                    schedule.append(commercialClips[adIdx % commercialClips.count])
                    adIdx += 1
                }
                if !idents.isEmpty {
                    schedule.append(idents[identIdx % idents.count])
                    identIdx += 1
                }
            }

            if !news.isEmpty && (i + 1) % newsEvery == 0 {
                schedule.append(news[newsIdx % news.count])
                newsIdx += 1
            }
        }
        return schedule
    }

    private static func isIntoAdsClip(_ clip: AudioClip) -> Bool {
        let lowerTitle = clip.title.lowercased()
        let lowerPath = clip.relativePath.lowercased()
        return lowerTitle.contains("into ads")
            || lowerTitle.contains("into_ads")
            || lowerPath.contains("into-ads")
            || lowerPath.contains("into_ads")
    }

    private static func matchingDJClip(for track: AudioClip, from candidates: [AudioClip]) -> AudioClip? {
        guard !candidates.isEmpty else { return nil }
        let needleTitle = track.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard needleTitle.count >= 3 else { return nil }
        return candidates.first { clip in
            clip.title.lowercased().contains(needleTitle)
        }
    }

    private static func stableSeed(for text: String) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hash
    }

    private struct CachedSchedule {
        let signature: String
        let clips: [AudioClip]
        let cumulativeEndTimes: [TimeInterval]
        let totalDuration: TimeInterval
    }

    private static let scheduleLock = NSLock()
    private static var scheduleCache: [String: CachedSchedule] = [:]

    private static func cachedSchedule(
        for station: RadioStation,
        library: StationAudioLibrary,
        cadence: DJCadence
    ) -> CachedSchedule {
        let key = "\(station.id)|\(cadence.rawValue)"
        let signature = "\(library.tracks.count):\(library.djClips.count):\(library.ads.count):\(library.idents.count):\(library.news.count):\(library.tracks.first?.id ?? ""):\(library.tracks.last?.id ?? "")"

        scheduleLock.lock()
        if let hit = scheduleCache[key], hit.signature == signature {
            scheduleLock.unlock()
            return hit
        }
        scheduleLock.unlock()

        let clips = buildDynamicSchedule(for: station, library: library, cadence: cadence)
        var endTimes: [TimeInterval] = []
        endTimes.reserveCapacity(clips.count)
        var running = 0.0
        for clip in clips {
            running += max(1.0, clip.duration)
            endTimes.append(running)
        }
        let built = CachedSchedule(signature: signature, clips: clips, cumulativeEndTimes: endTimes, totalDuration: running)

        scheduleLock.lock()
        scheduleCache[key] = built
        scheduleLock.unlock()
        return built
    }

    private static func scheduleIndex(cumulativeEndTimes: [TimeInterval], offset: TimeInterval) -> Int {
        guard !cumulativeEndTimes.isEmpty else { return 0 }
        var lo = 0
        var hi = cumulativeEndTimes.count - 1
        while lo < hi {
            let mid = (lo + hi) >> 1
            if cumulativeEndTimes[mid] <= offset {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    private static func deterministicShuffle<T>(_ items: [T], using rng: inout SeededGenerator) -> [T] {
        guard items.count > 1 else { return items }
        var copy = items
        for i in stride(from: copy.count - 1, through: 1, by: -1) {
            let j = Int(rng.next() % UInt64(i + 1))
            if i != j { copy.swapAt(i, j) }
        }
        return copy
    }
}

private struct SeededGenerator {
    private var state: UInt64
    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
