import XCTest
@testable import GTA6Radio

final class BroadcastTimelineEngineTests: XCTestCase {
    func testLiveOffsetWrapsIntoDuration() {
        let date = Date(timeIntervalSince1970: 3725.5)
        let offset = BroadcastTimelineEngine.liveOffset(duration: 1800.0, now: date)
        XCTAssertEqual(offset, 125.5, accuracy: 0.001)
    }

    func testCatchUpContinuousVsFinite() {
        let looped = BroadcastTimelineEngine.catchUp(start: 995, elapsedMs: 10_000, duration: 1000, loop: true)
        XCTAssertEqual(looped, 5, accuracy: 0.001)

        let clamped = BroadcastTimelineEngine.catchUp(start: 995, elapsedMs: 10_000, duration: 1000, loop: false)
        XCTAssertEqual(clamped, 1000, accuracy: 0.001)
    }

    func testTrackAtBinarySearch() {
        let tracks = [
            TimedTrack(t: 0, title: "Chappell Roan — HOT TO GO!"),
            TimedTrack(t: 187, title: "Ariana Grande & Zedd — Break Free"),
            TimedTrack(t: 400, title: "Robyn — Show Me Love")
        ]
        XCTAssertEqual(BroadcastTimelineEngine.trackAt(tracks, time: 0)?.title, "Chappell Roan — HOT TO GO!")
        XCTAssertEqual(BroadcastTimelineEngine.trackAt(tracks, time: 250)?.title, "Ariana Grande & Zedd — Break Free")
        XCTAssertEqual(BroadcastTimelineEngine.trackAt(tracks, time: 900)?.title, "Robyn — Show Me Love")
    }

    func testResumeStartsAtBeginningAndUsesSavedContinuousOffsetForMetadata() {
        let station = RadioCatalog.shared.station(id: "flash-fm") ?? .radioOff
        let clip = AudioClip(
            id: "full", title: "Full Recording", artist: "", kind: .music,
            duration: 1800, localURL: nil, remoteURL: nil,
            relativePath: "flash-fm/full.m4a", byteSize: 0
        )
        let library = StationAudioLibrary(stationId: station.id, continuous: clip)
        let first = BroadcastTimelineEngine.firstSegment(for: station, library: library, cadence: .authentic)
        XCTAssertEqual(first.offsetInSegment, 0)
        XCTAssertEqual(first.clip?.id, clip.id)

        let resumed = BroadcastTimelineEngine.continuousSegment(for: station, clip: clip, offset: 250)
        XCTAssertEqual(resumed.offsetInSegment, 250)
        if let track = BroadcastTimelineEngine.trackAt(station.timedTracks, time: 250) {
            XCTAssertEqual(resumed.title, track.parsedArtistAndTrack.track)
        }
    }

    func testStepStationWrapsCorrectly() {
        let ids = ["flash-fm", "vice-city-fm", "v-rock"]
        XCTAssertEqual(BroadcastTimelineEngine.stepStation(ids: ids, currentID: "v-rock", delta: 1), 0)
        XCTAssertEqual(BroadcastTimelineEngine.stepStation(ids: ids, currentID: "flash-fm", delta: -1), 2)
        XCTAssertEqual(BroadcastTimelineEngine.stepStation(ids: ids, currentID: nil, delta: 1), 0)
        XCTAssertEqual(BroadcastTimelineEngine.stepStation(ids: ids, currentID: nil, delta: -1), 2)
    }

    func testDynamicScheduleInterleavesDJAndAdsDeterministically() {
        let station = RadioCatalog.shared.station(id: "flash-fm") ?? .radioOff
        let lib = StationAudioLibrary(
            stationId: "flash-fm",
            continuous: nil,
            tracks: [
                AudioClip(id: "t1", title: "Song 1", artist: "A", kind: .music, duration: 180, localURL: nil, remoteURL: nil, relativePath: "t1.m4a", byteSize: 10),
                AudioClip(id: "t2", title: "Song 2", artist: "B", kind: .music, duration: 180, localURL: nil, remoteURL: nil, relativePath: "t2.m4a", byteSize: 10),
                AudioClip(id: "t3", title: "Song 3", artist: "C", kind: .music, duration: 180, localURL: nil, remoteURL: nil, relativePath: "t3.m4a", byteSize: 10)
            ],
            djClips: [
                AudioClip(id: "dj1", title: "DJ Intro", artist: "Host", kind: .dj, duration: 20, localURL: nil, remoteURL: nil, relativePath: "dj1.m4a", byteSize: 10)
            ],
            ads: [
                AudioClip(id: "ad1", title: "Sprunk Ad", artist: "Ad", kind: .ad, duration: 15, localURL: nil, remoteURL: nil, relativePath: "ad1.m4a", byteSize: 10)
            ],
            idents: [
                AudioClip(id: "id1", title: "Flash FM Ident", artist: "Flash", kind: .ident, duration: 6, localURL: nil, remoteURL: nil, relativePath: "id1.m4a", byteSize: 10)
            ]
        )

        let first = BroadcastTimelineEngine.buildDynamicSchedule(for: station, library: lib, cadence: .authentic)
        let second = BroadcastTimelineEngine.buildDynamicSchedule(for: station, library: lib, cadence: .authentic)
        XCTAssertEqual(first.map(\.id), second.map(\.id))
        XCTAssertTrue(first.contains(where: { $0.kind == .dj }))
        XCTAssertTrue(first.contains(where: { $0.kind == .ad }))

        let musicOnly = BroadcastTimelineEngine.buildDynamicSchedule(for: station, library: lib, cadence: .musicOnly)
        XCTAssertTrue(musicOnly.allSatisfy { $0.kind == .music })
    }

    func testManifestDecoding() throws {
        let json = """
        {
          "version": 1,
          "baseURL": "https://cdn.example.com/gta6/",
          "stations": [
            {
              "id": "flash-fm",
              "continuous": {
                "title": "Flash FM Full",
                "path": "flash-fm/flash-fm.m4a",
                "duration": 19645
              }
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(AudioManifest.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.stations.first?.id, "flash-fm")
        XCTAssertEqual(decoded.stations.first?.continuous?.duration, 19645)
    }

    func testCatalogLoads23PlayableGTA6Stations() {
        XCTAssertEqual(RadioCatalog.shared.playableStations.count, 23)
        XCTAssertEqual(RadioCatalog.shared.allStationsWithOff.count, 24)
        XCTAssertNotNil(RadioCatalog.shared.station(id: "flash-fm"))
        XCTAssertNotNil(RadioCatalog.shared.station(id: "the-wipe"))
        XCTAssertNil(RadioCatalog.shared.station(id: "the-sniper-of-la-perle"))
        XCTAssertNil(RadioCatalog.shared.station(id: "drunk-kings"))
        XCTAssertNil(RadioCatalog.shared.station(id: "fuck-marry-murder"))
    }

    func testDynamicSchedulePairsDJIntroOutroAndIntoAds() {
        let station = RadioCatalog.shared.station(id: "flash-fm") ?? .radioOff
        let song1 = AudioClip(id: "s1", title: "HOT TO GO!", artist: "Chappell Roan", kind: .music, duration: 180, localURL: nil, remoteURL: nil, relativePath: "s1.m4a", byteSize: 10)
        let song2 = AudioClip(id: "s2", title: "Run Away With Me", artist: "Carly Rae Jepsen", kind: .music, duration: 190, localURL: nil, remoteURL: nil, relativePath: "s2.m4a", byteSize: 10)
        let intro = AudioClip(id: "dj-in", title: "DJ Intro - Chappell Roan - HOT TO GO! 01", artist: "Host", kind: .dj, duration: 12, localURL: nil, remoteURL: nil, relativePath: "in.m4a", byteSize: 10)
        let outro = AudioClip(id: "dj-out", title: "DJ Outro - Chappell Roan - HOT TO GO! 01", artist: "Host", kind: .dj, duration: 10, localURL: nil, remoteURL: nil, relativePath: "out.m4a", byteSize: 10)
        let intoAds = AudioClip(id: "into-ads", title: "DJ Into Ads 01", artist: "Host", kind: .ad, duration: 8, localURL: nil, remoteURL: nil, relativePath: "into_ads.m4a", byteSize: 10)
        let ad = AudioClip(id: "ad1", title: "Sprunk Ad", artist: "Ad", kind: .ad, duration: 15, localURL: nil, remoteURL: nil, relativePath: "ad1.m4a", byteSize: 10)

        let lib = StationAudioLibrary(
            stationId: "flash-fm",
            continuous: nil,
            tracks: [song1, song2],
            djClips: [intro, outro],
            ads: [ad, intoAds],
            idents: []
        )

        let sched = BroadcastTimelineEngine.buildDynamicSchedule(for: station, library: lib, cadence: .frequent)
        let ids = sched.map(\.id)
        if let s1Idx = ids.firstIndex(of: "s1") {
            XCTAssertGreaterThan(s1Idx, 0)
            XCTAssertEqual(ids[s1Idx - 1], "dj-in")
            XCTAssertLessThan(s1Idx + 1, ids.count)
            XCTAssertEqual(ids[s1Idx + 1], "dj-out")
        } else {
            XCTFail("Missing s1 in schedule")
        }
        if let adIdx = ids.firstIndex(of: "ad1") {
            XCTAssertGreaterThan(adIdx, 0)
            XCTAssertEqual(ids[adIdx - 1], "into-ads")
        } else {
            XCTFail("Missing ad1 in schedule")
        }
    }

    @MainActor
    func testCustomRemoteTogglePreservesURLAndIsMutuallyExclusive() {
        let manager = RadioLibraryManager.shared
        let prevCustom = manager.useCustomRemoteSource
        let prevBackup = manager.useGTAMusicFunSource
        let prevURL = manager.remoteManifestOrBaseURL
        defer {
            manager.saveCustomRemoteURL(prevURL)
            if prevCustom {
                manager.useCustomRemoteSource = true
            } else {
                manager.useCustomRemoteSource = false
                manager.useGTAMusicFunSource = prevBackup
            }
        }

        // Blank URL cannot activate custom source
        manager.saveCustomRemoteURL("")
        manager.useCustomRemoteSource = true
        XCTAssertFalse(manager.useCustomRemoteSource)

        let customBase = "https://example.com/custom-radio/"
        manager.saveCustomRemoteURL(customBase)
        manager.useCustomRemoteSource = true

        XCTAssertFalse(manager.useGTAMusicFunSource)
        XCTAssertEqual(
            manager.library(for: "flash-fm")?.continuous?.remoteURL?.absoluteString,
            "https://example.com/custom-radio/flash-fm.m4a"
        )

        // Turning ON backup automatically disables Custom Remote while preserving the URL
        manager.useGTAMusicFunSource = true
        XCTAssertFalse(manager.useCustomRemoteSource)
        XCTAssertEqual(manager.remoteManifestOrBaseURL, customBase)
        XCTAssertEqual(
            manager.library(for: "flash-fm")?.continuous?.remoteURL?.absoluteString,
            RadioCatalog.shared.station(id: "flash-fm")?.defaultStreamURL?.absoluteString
        )

        // Turning Custom Remote back ON automatically disables Backup & restores custom URL
        manager.useCustomRemoteSource = true
        XCTAssertFalse(manager.useGTAMusicFunSource)
        XCTAssertEqual(
            manager.library(for: "flash-fm")?.continuous?.remoteURL?.absoluteString,
            "https://example.com/custom-radio/flash-fm.m4a"
        )
    }

    @MainActor
    func testSingleFavoriteDoesNotIncludeExtraStations() {
        let controller = RadioAudioController.shared
        let prevFavs = controller.favoriteStationIDs
        defer {
            for id in controller.favoriteStationIDs where !prevFavs.contains(id) {
                controller.toggleFavorite(id)
            }
            for id in prevFavs where !controller.favoriteStationIDs.contains(id) {
                controller.toggleFavorite(id)
            }
        }

        for id in Array(controller.favoriteStationIDs) {
            controller.toggleFavorite(id)
        }
        XCTAssertTrue(controller.favoriteStationIDs.isEmpty)

        controller.toggleFavorite("kaleidoscope-fm")
        let filtered = RadioCatalog.shared.playableStations.filter { controller.isFavorite($0.id) }
        XCTAssertEqual(filtered.map(\.id), ["kaleidoscope-fm"])
    }

    func testMixCueSongIntoDJVoiceOverAndDJIntroIntoSong() {
        let songA = ResolvedBroadcastSegment(
            clip: nil, title: "Song A", artist: "Artist A", kind: .music,
            offsetInSegment: 0, segmentDuration: 180, isContinuousRecording: false, scheduleIndex: 0
        )
        let djOutro = ResolvedBroadcastSegment(
            clip: nil, title: "DJ Outro", artist: "Host", kind: .dj,
            offsetInSegment: 0, segmentDuration: 10, isContinuousRecording: false, scheduleIndex: 1
        )
        let djIntro = ResolvedBroadcastSegment(
            clip: nil, title: "DJ Intro", artist: "Host", kind: .dj,
            offsetInSegment: 0, segmentDuration: 8, isContinuousRecording: false, scheduleIndex: 2
        )
        let songB = ResolvedBroadcastSegment(
            clip: nil, title: "Song B", artist: "Artist B", kind: .music,
            offsetInSegment: 0, segmentDuration: 200, isContinuousRecording: false, scheduleIndex: 3
        )
        let continuous = ResolvedBroadcastSegment(
            clip: nil, title: "Mix", artist: "Host", kind: .music,
            offsetInSegment: 0, segmentDuration: 3600, isContinuousRecording: true
        )

        let cue1 = BroadcastTimelineEngine.mixCue(current: songA, next: djOutro)
        XCTAssertEqual(cue1?.style, .songIntoDJVoiceOver)
        XCTAssertEqual(Double(cue1?.duckVolume ?? 0), 0.34, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(cue1?.triggerBeforeEndSeconds ?? 0, 4.5)

        let cue2 = BroadcastTimelineEngine.mixCue(current: djIntro, next: songB)
        XCTAssertEqual(cue2?.style, .djIntroIntoSong)
        XCTAssertGreaterThanOrEqual(cue2?.triggerBeforeEndSeconds ?? 0, 2.2)

        let cue3 = BroadcastTimelineEngine.mixCue(current: songA, next: songB)
        XCTAssertEqual(cue3?.style, .musicCrossfade)

        XCTAssertNil(BroadcastTimelineEngine.mixCue(current: continuous, next: djOutro))
    }

    func testScheduleSegmentAtIndexWrapsDeterministically() {
        let station = RadioCatalog.shared.station(id: "flash-fm") ?? .radioOff
        let lib = StationAudioLibrary(
            stationId: "flash-fm",
            tracks: [
                AudioClip(id: "t1", title: "T1", artist: "A", kind: .music, duration: 150, localURL: nil, remoteURL: nil, relativePath: "t1.m4a", byteSize: 10),
                AudioClip(id: "t2", title: "T2", artist: "B", kind: .music, duration: 160, localURL: nil, remoteURL: nil, relativePath: "t2.m4a", byteSize: 10)
            ],
            djClips: [
                AudioClip(id: "dj1", title: "DJ 1", artist: "Host", kind: .dj, duration: 10, localURL: nil, remoteURL: nil, relativePath: "dj1.m4a", byteSize: 10)
            ]
        )
        let full = BroadcastTimelineEngine.buildDynamicSchedule(for: station, library: lib, cadence: .authentic)
        XCTAssertGreaterThan(full.count, 1)

        let wrapped = BroadcastTimelineEngine.segment(for: station, library: lib, cadence: .authentic, atIndex: full.count)
        let first = BroadcastTimelineEngine.segment(for: station, library: lib, cadence: .authentic, atIndex: 0)
        XCTAssertEqual(wrapped?.clip?.id, first?.clip?.id)

        let upcoming = BroadcastTimelineEngine.upcomingSegments(for: station, library: lib, cadence: .authentic, fromIndex: 0, count: 2)
        XCTAssertEqual(upcoming.count, 2)
        XCTAssertEqual(upcoming[0].scheduleIndex, 0)
        XCTAssertEqual(upcoming[1].scheduleIndex, 1)
    }

    @MainActor
    func testPartialCachePreservesFullRemoteStationLibrary() throws {
        let manager = RadioLibraryManager.shared
        let prevCustom = manager.useCustomRemoteSource
        let prevBackup = manager.useGTAMusicFunSource
        let prevURL = manager.remoteManifestOrBaseURL
        let stationID = "flash-fm"
        let testURL = URL(string: "https://example.com/v101-test/flash-fm.m4a")!
        let fakeCacheTarget = manager.cachedFileURL(for: stationID, relativePath: "flash-fm.m4a", remoteURL: testURL)

        defer {
            try? FileManager.default.removeItem(at: fakeCacheTarget)
            manager.saveCustomRemoteURL(prevURL)
            if prevCustom {
                manager.useCustomRemoteSource = true
            } else {
                manager.useCustomRemoteSource = false
                manager.useGTAMusicFunSource = prevBackup
            }
            manager.rescanLocalLibrary()
        }

        try FileManager.default.createDirectory(at: fakeCacheTarget.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: 8192).write(to: fakeCacheTarget)

        manager.saveCustomRemoteURL("https://example.com/v101-test/")
        manager.useCustomRemoteSource = true
        manager.rescanLocalLibrary()

        let lib = manager.library(for: stationID)
        XCTAssertEqual(lib?.sourceStatus, .cachedOffline)
        XCTAssertEqual(lib?.continuous?.localURL?.path, fakeCacheTarget.path)
        XCTAssertEqual(lib?.continuous?.remoteURL?.absoluteString, "https://example.com/v101-test/flash-fm.m4a")
        XCTAssertEqual(manager.cachedClipsCountByStation[stationID], 1)
    }
}
