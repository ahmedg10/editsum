import Foundation
import AVFoundation
import AppKit

#if !SYNC_CHECK
#error("Build this runner with -D SYNC_CHECK and run it through check.py.")
#endif

@main
struct Check {
    @MainActor static func checkPicture(_ item: AVPlayerItem, at start: Int) async throws {
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.videoComposition = item.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 32, height: 32)
        for offset in [0, 14, 15] {
            let result = try await generator.image(at: time(start + offset))
            let image = NSBitmapImageRep(cgImage: result.image)
            guard let pixel = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2),
                  pixel.blueComponent > 0.8, offset < 15 ? pixel.redComponent < 0.2 : pixel.redComponent > 0.8
            else { throw Problem("Delayed picture differs from the export at frame \(offset).") }
        }
        print("Preview holds the first blue frame and turns white on frame 15, matching export.")
    }

    @MainActor static func checkGain(_ preview: Preview, id: String, expected: Float) throws {
        guard let param = preview.item.audioMix?.inputParameters.first(where: { $0.trackID == preview.sound[id]?.trackID })
        else { throw Problem("Missing audio mix") }
        var gain: Float = 0
        precondition(param.getVolumeRamp(for: .zero, startVolume: &gain, endVolume: nil, timeRange: nil))
        precondition(abs(gain - expected) < 0.001)
    }

    static func shortSound() throws -> URL {
        let source = try AVAudioFile(forReading: library.appending(path: "music.wav"))
        let frames = AVAudioFrameCount(source.processingFormat.sampleRate * 0.42)
        guard let samples = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: frames)
        else { throw Problem("Cannot create the audio fixture.") }
        try source.read(into: samples, frameCount: frames)
        let url = library.appending(path: "short.wav")
        try AVAudioFile(forWriting: url, settings: source.fileFormat.settings).write(from: samples)
        return url
    }

    @MainActor static func main() async throws {
        guard CommandLine.arguments.count == 4 else { throw Problem("Run this check through check.py.") }
        let editor = Editor()
        func press(_ text: String, _ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: repeating, keyCode: 0)
            else { preconditionFailure("Cannot construct key event") }
            return editor.handleTimelineKey(event)
        }
        func waitForEdit() async throws {
            for _ in 0..<200 where !editor.busy.isEmpty || editor.loading {
                try await Task.sleep(for: .milliseconds(50))
            }
            if let problem = editor.problem ?? editor.syncProblem { throw Problem(problem) }
            precondition(editor.busy.isEmpty && !editor.loading)
        }
        func waitForRejection(_ reason: String) async throws {
            do {
                try await waitForEdit()
            } catch let error as Problem where error.errorDescription?.contains(reason) == true {
                editor.problem = nil
                return
            }
            throw Problem("Expected an edit to be rejected: \(reason)")
        }
        func playbackTime(after seconds: Double) async throws -> Double {
            for _ in 0..<250 {
                let value = editor.player.currentTime().seconds
                if let item = editor.player.currentItem, editor.player.rate > 0,
                   value >= seconds, value < item.duration.seconds { return value }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw Problem("Playback did not advance past \(seconds) seconds.")
        }
        editor.refresh()
        guard let before = editor.project else { throw Problem(editor.syncProblem ?? "Missing project") }
        let id = CommandLine.arguments[2]
        let start = Int(CommandLine.arguments[3])
        precondition(start == before.revision)
        try await waitForEdit()
        guard let preview = editor.preview else { throw Problem(editor.problem ?? "Missing preview") }
        let duration = try await preview.item.asset.load(.duration)
        precondition(abs(duration.seconds - 1.9) < 0.002)
        try await checkPicture(preview.item, at: before.sequence.clips[2].startFrame)
        editor.player.isMuted = true
        precondition(press(" "))
        let played = try await playbackTime(after: 0.15)
        precondition(editor.frame == 0)
        precondition(press(" ") && !editor.playing && editor.frame >= Int(played * 30))
        let paused = time(editor.frame).seconds
        for _ in 0..<100 where abs(editor.player.currentTime().seconds - paused) > 0.002 {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(abs(editor.player.currentTime().seconds - paused) <= 0.002)
        precondition(press(" "))
        let resumed = try await playbackTime(after: paused + 0.10)
        precondition(press("\u{F703}") && !editor.playing && editor.frame >= Int(resumed * 30) + 1)
        print("Pausing and stepping between timer ticks used the current picture.")
        editor.seek(0)
        precondition(press(" "))
        editor.adjusting = true
        let payload = #"{"id":"\#(id)","percent":41}"#
        _ = try await command(["edit", before.name, "volume", payload, "--rev", "\(before.revision)", "--actor", "AI"])
        editor.refresh()
        precondition(editor.pendingUpdate && editor.project?.revision == start)
        editor.adjusting = false
        editor.edit("volume", ["id": id, "percent": 90])
        try await waitForRejection("Conflict:")
        precondition(!editor.pendingUpdate && editor.project?.revision == before.revision + 1)
        precondition(editor.project?.sequence.audio.first?.percent == 41)
        precondition(editor.preview?.item === preview.item)
        try checkGain(preview, id: id, expected: 0.41)
        print("Stale slider edit rejected. AVPlayer kept the same item and picked up the CLI's 41% gain.")
        editor.edit("volume", ["id": id, "percent": 65])
        try await waitForEdit()
        let saved = try JSONDecoder().decode(Project.self, from: await command(["show"]))
        precondition(saved.revision == before.revision + 2 && saved.revision == editor.project?.revision)
        precondition(saved.lastEdit?.actor == "Editor" && saved.sequence.audio.first?.percent == 65)
        precondition(editor.preview?.item === preview.item)
        print("The CLI read the editor's 65% change from the active project.")

        let loadingEditor = Editor()
        loadingEditor.apply(before)
        guard let build = loadingEditor.build else { throw Problem("Missing preview build") }
        loadingEditor.apply(saved)
        precondition(loadingEditor.build == build && !build.isCancelled)
        await build.value
        guard let loaded = loadingEditor.preview else { throw Problem(loadingEditor.problem ?? "Preview failed") }
        try checkGain(loaded, id: id, expected: 0.65)
        print("A gain change during loading kept the same build and installed the latest mix.")

        editor.seek(0)
        precondition(press("\u{F703}", .shift) && !editor.playing && editor.frame == 30)
        precondition(press("\u{F702}") && editor.frame == 29)
        editor.selection = saved.sequence.clips[1].id
        editor.seek(15)
        precondition(!press("q") && !press("w"))
        editor.seek(18)
        editor.trimPending = true
        precondition(!press("\u{7f}") && !press("q"))
        editor.trimPending = false
        editor.modal = .title
        precondition(!press(" ") && !press("w"))
        editor.modal = nil
        precondition(!press("q", .command) && !press("\u{7f}", repeating: true))
        precondition(press("q"))
        try await waitForEdit()
        precondition(editor.selected?.inFrame == 21 && editor.frame == 15)
        precondition(editor.project?.sequence.clips.last?.startFrame == 24)
        editor.seek(20)
        precondition(press("w"))
        try await waitForEdit()
        precondition(editor.selected?.outFrame == 26 && editor.project?.sequence.length == 50)
        precondition(editor.project?.sequence.audio.first?.startFrame == 9)
        editor.selection = id
        editor.seek(15)
        precondition(press("q"))
        try await waitForEdit()
        precondition(editor.selected?.inFrame == 12 && editor.selected?.startFrame == 15 && editor.selected?.end == 45)
        editor.seek(27)
        editor.cut(.split)
        try await waitForEdit()
        precondition(editor.selected?.startFrame == 27 && editor.selected?.inFrame == 24)
        precondition(press("\u{7f}"))
        try await waitForEdit()
        precondition(editor.project?.sequence.audio.count == 1 && editor.selected?.end == 27)
        editor.trimPending = true
        editor.edit("trim", ["id": id, "inFrame": 24, "outFrame": 24])
        try await waitForRejection("Out frame")
        precondition(editor.trimPending && editor.selected?.inFrame == 12)
        editor.edit("trim", ["id": id, "inFrame": 13, "outFrame": 24])
        try await waitForEdit()
        precondition(!editor.trimPending && editor.selected?.inFrame == 13)
        print("Rejected timing stayed pending until the corrected edit saved.")
        editor.exportMovie()
        try await waitForEdit()
        precondition(editor.exported?.deletingLastPathComponent().lastPathComponent == "Final Edits")
        print("Frame stepping, protected inputs, video and audio trims, split, delete and export passed.")

        let name = "mix"
        editor.run(["new", name, "--shape", "square"], "Creating project")
        try await waitForEdit()
        precondition(editor.project?.name == name && editor.project?.cuts.isEmpty == true && editor.preview == nil)
        editor.run(["import", name, library.appending(path: "blue.mp4").path, "--rev", "0", "--actor", "Editor"], "Importing")
        try await waitForEdit()
        let imported = try JSONDecoder().decode(Project.self, from: await command(["show"]))
        precondition(imported.name == name && imported.cuts.first?.frames == 30 && imported.revision == 1)
        editor.run(["import", name, try shortSound().path, "--rev", "1", "--actor", "Editor"], "Importing")
        try await waitForEdit()
        guard let sound = editor.project?.cuts.last, sound.audioOnly else { throw Problem("Missing short sound") }
        editor.edit("add", ["source": sound.id])
        try await waitForEdit()
        precondition(editor.project?.sequence.length == 13 && press(" "))
        _ = try await playbackTime(after: 0.05)
        for _ in 0..<250 where editor.playing {
            try await Task.sleep(for: .milliseconds(20))
            editor.tick()
        }
        precondition(!editor.playing && editor.frame == 13 && press(" "))
        _ = try await playbackTime(after: 0.05)
        editor.pause()
        print("Replayed a 0.42-second audio-only timeline ending between frame boundaries.")

        // Process decomposes accented arguments on macOS. Cover the CLI's precomposed spelling too.
        precondition(["Été", "Zebra", "mix"].sorted(by: Project.namePrecedes) == ["mix", "Zebra", "Été"])
        _ = try await command(["new", "Été"])
        try FileManager.default.removeItem(at: library.appending(path: ".latest"))
        editor.refresh()
        let fallback = try JSONDecoder().decode(Project.self, from: await command(["show"]))
        let names = String(decoding: try await command(["list"]), as: UTF8.self).split(separator: "\n").map(String.init)
        precondition(editor.projects == names)
        precondition(editor.project?.name == fallback.name && fallback.name == names.first)
        let alias = before.name.lowercased()
        let insensitive = FileManager.default.fileExists(atPath: library.appending(path: alias).path)
        _ = try await command(["select", insensitive ? alias : before.name])
        editor.refresh()
        try await waitForEdit()
        precondition(editor.project?.name == before.name)
        print("The editor and CLI agree on new projects, imports, fallback order and active project spelling.")
    }
}
