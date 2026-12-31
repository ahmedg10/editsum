import Foundation
import AppKit
import AVFoundation
import Observation

struct Source: Decodable, Identifiable {
    let id, label, file: String
    let frames: Int
    let kind, waveform: String?
    let hasAudio: Bool?
    var audioOnly: Bool { kind == "audio" }
}

struct Clip: Decodable, Identifiable {
    let id, cut: String
    let startFrame, inFrame, outFrame: Int
    let volume: Double?
    let muted: Bool?
    var length: Int { outFrame - inFrame }
    var end: Int { startFrame + length }
    var percent: Int { Int(((volume ?? 1) * 100).rounded()) }
    var gain: Float { muted == true ? 0 : Float(volume ?? 1) }
}

struct SequenceData: Decodable {
    let width, height, fps: Int
    let clips, audio: [Clip]
    var all: [Clip] { clips + audio }
    var length: Int { clips.last?.end ?? audio.map(\.end).max() ?? 0 }
}

struct Revision: Decodable, Identifiable {
    let revision: Int
    let actor, summary: String
    var id: Int { revision }
}

struct Project: Decodable {
    struct Edit: Decodable {
        let actor, summary: String
        let clip: String?
    }
    let name, format: String
    let revision, schemaVersion: Int
    let sequence: SequenceData
    let cuts: [Source]
    let lastEdit: Edit?

    // projects.names() orders case-folded code points, not localized display names.
    static func namePrecedes(_ lhs: String, _ rhs: String) -> Bool {
        func key(_ name: String) -> String.UnicodeScalarView {
            name.folding(options: .caseInsensitive, locale: nil).unicodeScalars
        }
        return key(lhs).lexicographicallyPrecedes(key(rhs))
    }

    func source(_ row: Clip) -> Source? { cuts.first { $0.id == row.cut } }
    func file(_ relative: String) throws -> URL {
        let base = library.appending(path: name, directoryHint: .isDirectory)
        let url = base.appending(path: relative)
        guard !name.contains("/"), !name.hasPrefix("."), !relative.contains("../"),
              url.resolvingSymlinksInPath().path.hasPrefix(base.resolvingSymlinksInPath().path + "/") else {
            throw Problem("Invalid media path: \(relative)")
        }
        return url
    }
    func sameTiming(as previous: Project) -> Bool {
        guard name == previous.name, sequence.all.count == previous.sequence.all.count else { return false }
        return zip(sequence.all, previous.sequence.all).allSatisfy { a, b in
            a.id == b.id && a.cut == b.cut && a.inFrame == b.inFrame &&
            a.outFrame == b.outFrame && a.startFrame == b.startFrame
        }
    }
}

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

#if SYNC_CHECK
let library = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
#else
let library = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Movies/Video Edit")
#endif
func time(_ frame: Int) -> CMTime { CMTime(value: Int64(frame), timescale: 30) }
func clock(_ frame: Int) -> String {
    String(format: "%02d:%02d:%02d", frame / 1800, frame / 30 % 60, frame % 30)
}

@MainActor
struct Preview {
    let item: AVPlayerItem
    let sound: [String: AVCompositionTrack]

    func mix(_ project: Project, adjusting id: String? = nil, gain: Float = 0) {
        let mix = AVMutableAudioMix()
        mix.inputParameters = project.sequence.all.compactMap { row in
            guard let track = sound[row.id] else { return nil }
            let param = AVMutableAudioMixInputParameters(track: track)
            param.setVolume(row.id == id && row.muted != true ? gain : row.gain, at: .zero)
            return param
        }
        item.audioMix = mix
    }

    private static func insertVideo(_ span: CMTimeRange, of input: AVAssetTrack,
                                    into output: AVMutableCompositionTrack, at position: CMTime) async throws {
        let segments = try await input.load(.segments)
        guard let first = segments.first(where: { !$0.isEmpty })?.timeMapping.target.start,
              first > span.start else {
            try output.insertTimeRange(span, of: input, at: position)
            return
        }
        // Match FFmpeg's fps:start_time=0: hold the first picture without shifting later frames or sound.
        let gap = min(first - span.start, span.duration)
        let tick = CMTime(value: 1, timescale: try await input.load(.naturalTimeScale))
        try output.insertTimeRange(CMTimeRange(start: first, duration: tick), of: input, at: position)
        output.scaleTimeRange(CMTimeRange(start: position, duration: tick), toDuration: gap)
        if first < span.end {
            try output.insertTimeRange(CMTimeRange(start: first, end: span.end), of: input, at: position + gap)
        }
    }

    static func build(_ project: Project) async throws -> Preview {
        let seq = project.sequence
        let movie = AVMutableComposition()
        let canvas = CGSize(width: seq.width, height: seq.height)
        var instructions = [AVMutableVideoCompositionInstruction]()
        var sound = [String: AVCompositionTrack]()
        for row in seq.all where row.startFrame < seq.length {
            try Task.checkCancellation()
            guard let src = project.source(row) else { throw Problem("Unknown source: \(row.cut)") }
            let asset = AVURLAsset(url: try project.file(src.file))
            let span = CMTimeRange(start: time(row.inFrame), duration: time(min(row.length, seq.length - row.startFrame)))
            let at = time(row.startFrame)
            if !src.audioOnly {
                guard let input = try await asset.loadTracks(withMediaType: .video).first,
                      let output = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                else { throw Problem("Cannot preview \(src.label). Check its video format.") }
                let size = try await input.load(.naturalSize)
                let transform = try await input.load(.preferredTransform)
                let bounds = CGRect(origin: .zero, size: size).applying(transform)
                let scale = min(canvas.width / bounds.width, canvas.height / bounds.height)
                let fit = transform.concatenating(.init(scaleX: scale, y: scale))
                    .concatenating(.init(translationX: canvas.width / 2 - bounds.midX * scale,
                                         y: canvas.height / 2 - bounds.midY * scale))
                try await insertVideo(span, of: input, into: output, at: at)
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: output)
                layer.setTransform(fit, at: at)
                let instruction = AVMutableVideoCompositionInstruction()
                instruction.timeRange = CMTimeRange(start: at, duration: span.duration)
                instruction.layerInstructions = [layer]
                instructions.append(instruction)
            }
            if src.hasAudio == true {
                guard let input = try await asset.loadTracks(withMediaType: .audio).first,
                      let output = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                else { throw Problem("Cannot preview audio for \(src.label).") }
                let available = try await input.load(.timeRange)
                let overlap = span.intersection(available)
                if !overlap.isEmpty {
                    try output.insertTimeRange(overlap, of: input, at: at + (overlap.start - span.start))
                    sound[row.id] = output
                }
            }
        }
        let item = AVPlayerItem(asset: movie)
        if !instructions.isEmpty {
            let video = AVMutableVideoComposition()
            video.renderSize = canvas
            video.frameDuration = time(1)
            video.instructions = instructions
            item.videoComposition = video
        }
        return Preview(item: item, sound: sound)
    }
}

@concurrent
func command(_ args: [String]) async throws -> Data {
    guard let tool = Bundle.main.url(forResource: "video-edit", withExtension: nil) else {
        throw Problem("The app is missing its CLI.")
    }
    let process = Process(), pipe = Pipe()
    if let python = Bundle.main.object(forInfoDictionaryKey: "EditsumPython") as? String {
        // Finder doesn't inherit the shell's virtual environment.
        guard FileManager.default.isExecutableFile(atPath: python) else {
            throw Problem("Rebuild Editsum with an active Python environment. Its interpreter is missing.")
        }
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-B", tool.path] + args
    } else {
        process.executableURL = tool
        process.arguments = args
    }
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let result = try pipe.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw Problem(String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return result
}

@Observable @MainActor
final class Editor {
    var projects = [String]()
    var project: Project?
    var selection: String?
    var selected: Clip? { project?.sequence.all.first { $0.id == selection } }
    var readyForCommand: Bool {
        busy.isEmpty && !adjusting && !trimPending && modal == nil && problem == nil && syncProblem == nil
    }
    var canCut: Bool {
        guard readyForCommand, let selected else { return false }
        return selected.startFrame < frame && frame < selected.end
    }
    var canExport: Bool { readyForCommand && project?.sequence.clips.isEmpty == false }
    var frame = 0
    var busy = ""
    var problem: String?
    var syncProblem: String?
    var versions = [Revision]()
    var exported: URL?
    var modal: Panel?
    var adjusting = false
    var trimPending = false
    var pendingUpdate = false
    var player = AVPlayer()
    var preview: Preview?
    var playing = false
    var loading = false
    @ObservationIgnored private(set) var build: Task<Void, Never>?
    @ObservationIgnored private var bytes = Data()
    @ObservationIgnored private var failedItem: AVPlayerItem?
    enum Panel: String, Identifiable {
        case new, title, clip, history
        var id: String { rawValue }
    }

    func refresh(force: Bool = false) {
        do {
            let fm = FileManager.default
            if !fm.fileExists(atPath: library.path) {
                try fm.createDirectory(at: library, withIntermediateDirectories: true)
            }
            let folders = try fm.contentsOfDirectory(at: library, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                      options: .skipsHiddenFiles)
            let names = try folders.filter {
                try $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true &&
                    fm.fileExists(atPath: $0.appending(path: "project.v2").path)
            }.map(\.lastPathComponent).sorted(by: Project.namePrecedes)
            if names != projects { projects = names }
            let pointer = library.appending(path: ".latest")
            let latest = fm.fileExists(atPath: pointer.path) ? try String(contentsOf: pointer, encoding: .utf8) : ""
            guard let name = names.first(where: { $0.utf8.elementsEqual(latest.utf8) }) ?? names.first else {
                if project != nil { clearPreview() }
                project = nil
                trimPending = false
                pendingUpdate = false
                bytes = Data()
                syncProblem = nil
                return
            }
            let data = try Data(contentsOf: library.appending(path: name).appending(path: "project.v2"))
            if !force && (adjusting || trimPending || modal != nil) {
                if pendingUpdate != (data != bytes) { pendingUpdate = data != bytes }
                return
            }
            if pendingUpdate { pendingUpdate = false }
            if data != bytes || force {
                let updated = try JSONDecoder().decode(Project.self, from: data)
                guard updated.name == name, updated.format == "video-edit-draft", updated.schemaVersion == 1,
                      updated.sequence.fps == 30, updated.sequence.width > 0, updated.sequence.height > 0
                else { throw Problem("Project name or format mismatch.") }
                for source in updated.cuts {
                    guard (1...Int(Int32.max)).contains(source.frames) else { throw Problem("Invalid source length: \(source.label)") }
                    let url = try updated.file(source.file)
                    guard fm.fileExists(atPath: url.path) else { throw Problem("Missing media: \(source.label)") }
                }
                for row in updated.sequence.all {
                    guard let source = updated.source(row), row.inFrame >= 0, row.outFrame <= source.frames,
                          row.inFrame < row.outFrame, row.startFrame >= 0, row.startFrame <= Int(Int32.max),
                          (0...1).contains(row.volume ?? 1) else {
                        throw Problem("Invalid clip: \(row.id)")
                    }
                }
                if data != bytes || preview == nil && !loading {
                    apply(updated)
                } else if force {
                    preview?.mix(updated)
                }
                bytes = data
            }
            if syncProblem != nil { syncProblem = nil }
        } catch { syncProblem = "Sync paused: \(error.localizedDescription)" }
    }

    private func clearPreview() {
        build?.cancel()
        build = nil
        player.pause()
        playing = false
        loading = false
        preview = nil
        player.replaceCurrentItem(with: nil)
    }

    func apply(_ updated: Project) {
        let previous = project
        let switched = updated.name != previous?.name
        project = updated
        if switched || updated.revision != previous?.revision { trimPending = false }
        if switched {
            selection = nil
            frame = 0
            exported = nil
        }
        if selected == nil {
            selection = updated.sequence.audio.first?.id ?? updated.sequence.clips.first?.id
        }
        if let previous, loading || preview != nil, updated.sameTiming(as: previous) {
            preview?.mix(updated)
            return
        }
        clearPreview()
        frame = min(frame, max(0, updated.sequence.length - 1))
        loading = updated.sequence.length > 0
        guard loading else { return }
        build = Task {
            do {
                let result = try await Preview.build(updated)
                try Task.checkCancellation()
                // Gain or mute may have changed while the tracks loaded.
                guard let project else { return }
                result.mix(project)
                preview = result
                player.replaceCurrentItem(with: result.item)
                seek(frame)
                loading = false
            } catch {
                if !Task.isCancelled {
                    loading = false
                    problem = "Preview: \(error.localizedDescription)"
                }
            }
        }
    }

    private var playbackFrame: Int {
        let position = player.currentTime()
        guard position.isNumeric else { return frame }
        // Audio may stop partway through the last 30 fps frame counted by the CLI.
        if let item = player.currentItem, item.duration.isNumeric, position >= item.duration {
            return project?.sequence.length ?? frame
        }
        return max(0, Int(position.convertScale(30, method: .roundTowardZero).value))
    }

    func tick() {
        if let item = player.currentItem, item.status == .failed, failedItem !== item {
            failedItem = item
            problem = item.error?.localizedDescription ?? "Preview could not play this media."
        }
        if playing {
            frame = playbackFrame
            if player.rate == 0 && player.timeControlStatus != .waitingToPlayAtSpecifiedRate { playing = false }
        }
    }

    func seek(_ position: Int) {
        if playing {
            player.pause()
            playing = false
        }
        frame = max(0, min(position, project?.sequence.length ?? 0))
        player.seek(to: time(frame), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(_ offset: Int) {
        if playing {
            player.pause()
            playing = false
            frame = playbackFrame
        }
        seek(frame + offset)
    }

    func pause() {
        if playing { step(0) }
    }

    func toggle() {
        guard preview != nil else { return }
        if playing { pause(); return }
        if frame >= (project?.sequence.length ?? 0) { seek(0) }
        player.play()
        playing = true
    }

    enum Cut { case trimStart, trimEnd, split }

    func cut(_ operation: Cut) {
        guard canCut, let row = selected else { return }
        let sourceFrame = row.inFrame + (frame - row.startFrame)
        switch operation {
        case .trimStart:
            // Video ripples; a standalone sound keeps its remaining samples in sync with picture.
            edit("trim", ["id": row.id, "inFrame": sourceFrame, "outFrame": row.outFrame, "start": frame], select: true)
        case .trimEnd:
            edit("trim", ["id": row.id, "inFrame": row.inFrame, "outFrame": sourceFrame])
        case .split:
            edit("split", ["id": row.id, "frame": frame], select: true)
        }
    }

    func exportMovie() {
        guard canExport, let project else { return }
        run(["export", project.name, "--rev", "\(project.revision)"], "Exporting r\(project.revision)")
    }

    func handleTimelineKey(_ event: NSEvent) -> Bool {
        guard readyForCommand, project != nil,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        let shift = event.modifierFlags.contains(.shift)
        if event.specialKey == .leftArrow || event.specialKey == .rightArrow {
            let distance = shift ? 30 : 1
            step(event.specialKey == .leftArrow ? -distance : distance)
            return true
        }
        guard !shift, !event.isARepeat else { return false }
        switch event.specialKey {
        case .delete, .deleteForward, .backspace:
            guard let selected else { return false }
            edit("remove", ["id": selected.id])
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case " ": toggle()
            case "q" where canCut: cut(.trimStart)
            case "w" where canCut: cut(.trimEnd)
            default: return false
            }
        }
        return true
    }

    func run(_ args: [String], _ title: String, selectResult: Bool = false) {
        guard busy.isEmpty else { return }
        busy = title
        let original = project?.name
        Task {
            defer { busy = "" }
            do {
                let data = try await command(args)
                refresh(force: true)
                if selectResult, original == project?.name {
                    let saved = try JSONDecoder().decode(Project.self, from: data)
                    if let id = saved.lastEdit?.clip, saved.revision == project?.revision {
                        selection = id
                        if let selected { seek(selected.startFrame) }
                    }
                }
                if args.first == "history" {
                    versions = try JSONDecoder().decode([Revision].self, from: data)
                    if project?.name == original && project?.revision == versions.first?.revision { modal = .history }
                    else { throw Problem("The project changed. Reopen History.") }
                }
                if args.first == "export", original == project?.name {
                    struct Export: Decodable { let file: String }
                    exported = URL(fileURLWithPath: try JSONDecoder().decode(Export.self, from: data).file)
                }
            } catch {
                refresh(force: true)
                if let project { preview?.mix(project) }
                problem = error.localizedDescription
            }
        }
    }

    func edit(_ action: String, _ values: [String: Any], select: Bool = false) {
        guard let project else { return }
        do {
            let data = try JSONSerialization.data(withJSONObject: values)
            run(["edit", project.name, action, String(decoding: data, as: UTF8.self),
                 "--rev", "\(project.revision)", "--actor", "Editor"],
                action == "clip" ? "Rendering clip" : "Saving", selectResult: select)
        } catch { problem = error.localizedDescription }
    }
}
