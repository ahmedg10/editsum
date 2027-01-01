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

    @MainActor static func key(_ text: String, _ flags: NSEvent.ModifierFlags = [],
                               repeating: Bool = false, code: UInt16 = 0) -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: repeating, keyCode: text == "\u{1b}" ? 53 : code)
        else { preconditionFailure("Cannot construct key event") }
        return event
    }

    @MainActor static func checkShortcuts(_ preferences: UserDefaults) throws {
        let editor = Editor(preferences: preferences)
        editor.modal = .shortcuts
        var draft = ShortcutDraft(keys: editor.shortcuts, recording: .split)
        for (event, reason) in [(key("q"), "Trim start"), (key("q", .command), "reserved"),
                                (key(",", .command), "reserved"), (key("\t"), "A–Z"), (key("k", .function), "Fn")] {
            draft.record(event)
            precondition(draft.warning?.contains(reason) == true && draft.recording == .split && draft.keys == editor.shortcuts)
        }
        draft.record(key("\u{1b}"))
        precondition(draft.recording == nil && draft.warning == nil && draft.keys == editor.shortcuts)
        draft.recording = .split
        draft.record(key("s", repeating: true))
        precondition(draft.recording == .split)
        draft.record(key("K", [.shift, .command]))
        precondition(draft.keys[.split].description == "⇧⌘K" && draft.warning == nil && draft.recording == nil)
        draft.recording = .newProject
        draft.record(key("p", [.control, .option]))
        precondition(editor.shortcuts == Shortcuts() && !editor.handleShortcut(key("n", .command)))
        try editor.saveShortcuts(draft.keys)
        precondition(editor.modal == nil && editor.shortcuts == draft.keys)
        editor.modal = .shortcuts
        draft = ShortcutDraft()
        editor.modal = nil // Cancel a draft reset.
        precondition(editor.shortcuts != draft.keys && Editor(preferences: preferences).shortcuts == editor.shortcuts)
    }

    @MainActor static func main() async throws {
        guard CommandLine.arguments.count == 4 else { throw Problem("Run this check through check.py.") }
        let domain = "editsum-check-\(UUID())"
        guard let preferences = UserDefaults(suiteName: domain) else { throw Problem("Missing test preferences") }
        defer { preferences.removePersistentDomain(forName: domain) }
        try checkShortcuts(preferences)
        let editor = Editor(preferences: preferences)
        func press(_ text: String, _ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) -> Bool {
            editor.handleShortcut(key(text, flags, repeating: repeating))
        }
        func blocked(_ text: String, _ flags: NSEvent.ModifierFlags = [], because reason: String) {
            let frame = editor.frame, selection = editor.selection, revision = editor.project?.revision, busy = editor.busy
            precondition(press(text, flags) && editor.shortcutNotice?.contains(reason) == true, reason)
            precondition(editor.frame == frame && editor.selection == selection && !editor.playing)
            precondition(editor.project?.revision == revision && editor.busy == busy && editor.modal == nil)
        }
        func waitForEdit(_ editor: Editor = editor) async throws {
            for _ in 0..<200 where !editor.busy.isEmpty || editor.loading {
                try await Task.sleep(for: .milliseconds(50))
            }
            if let problem = editor.problem ?? editor.syncProblem { throw Problem(problem) }
            precondition(editor.busy.isEmpty && !editor.loading)
        }
        func waitForRejection(_ reason: String, on editor: Editor = editor) async throws {
            do {
                try await waitForEdit(editor)
            } catch let error as Problem where error.errorDescription?.contains(reason) == true {
                precondition(!editor.handleShortcut(key("q")) && editor.problem == error.errorDescription)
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
        blocked("i", .command, because: "open a project")
        precondition(!press("n", .command) && !press("p", .control))
        precondition(press("p", [.control, .option]) && editor.modal == .new && editor.shortcutNotice == nil)
        editor.modal = nil
        editor.refresh()
        guard let before = editor.project else { throw Problem(editor.syncProblem ?? "Missing project") }
        let id = CommandLine.arguments[2]
        let start = Int(CommandLine.arguments[3])
        precondition(start == before.revision)
        blocked(" ", because: "loading")
        try await waitForEdit()
        precondition(editor.shortcutNotice == nil)
        guard let preview = editor.preview else { throw Problem(editor.problem ?? "Missing preview") }
        let duration = try await preview.item.asset.load(.duration)
        precondition(abs(duration.seconds - 1.9) < 0.002)
        try await checkPicture(preview.item, at: before.sequence.clips[2].startFrame)
        editor.player.isMuted = true
        precondition(press(" "))
        precondition(press(" ", repeating: true) && editor.playing)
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

        let unavailable = Editor(preferences: preferences)
        unavailable.apply(Project(name: before.name, format: before.format, revision: before.revision,
                                  schemaVersion: before.schemaVersion, sequence: before.sequence, cuts: [], lastEdit: nil))
        try await waitForRejection("Unknown source", on: unavailable)
        precondition(unavailable.handleShortcut(key(" ")) && unavailable.shortcutNotice?.contains("Unknown source") == true)

        let loadingEditor = Editor(preferences: preferences)
        loadingEditor.apply(before)
        guard let build = loadingEditor.build else { throw Problem("Missing preview build") }
        loadingEditor.apply(saved)
        precondition(loadingEditor.build == build && !build.isCancelled)
        await build.value
        guard let loaded = loadingEditor.preview else { throw Problem(loadingEditor.problem ?? "Preview failed") }
        try checkGain(loaded, id: id, expected: 0.65)
        print("A gain change during loading kept the same build and installed the latest mix.")

        editor.seek(saved.sequence.length)
        blocked("\u{F703}", because: "at the end")
        precondition(press("\u{F702}", .shift) && editor.frame == saved.sequence.length - 30)
        editor.seek(0)
        blocked("\u{F702}", because: "at the start")
        precondition(press("\u{F703}", [.shift, .function, .numericPad], repeating: true) && !editor.playing && editor.frame == 30)
        precondition(editor.shortcutNotice == nil && !press("\u{F702}", .option))
        precondition(press("\u{F702}") && editor.frame == 29)
        editor.selection = nil
        blocked("\u{7f}", because: "Select a clip")
        editor.selection = saved.sequence.clips[1].id
        precondition(editor.shortcutNotice == nil)
        editor.seek(15)
        blocked("q", because: "inside")
        blocked("w", because: "inside")
        blocked("K", [.shift, .command], because: "⇧⌘K")
        editor.seek(18)
        precondition(editor.canCut && editor.shortcutNotice == nil)
        editor.trimPending = true
        blocked("\u{7f}", because: "Apply timing")
        blocked("q", because: "Apply timing")
        editor.trimPending = false
        precondition(editor.shortcutNotice == nil)
        editor.adjusting = true
        blocked("w", because: "slider")
        editor.adjusting = false
        precondition(editor.shortcutNotice == nil)
        editor.busy = "Saving"
        blocked("q", because: "Wait")
        editor.busy = ""
        precondition(editor.shortcutNotice == nil)
        editor.modal = .title
        precondition(!press(" ") && !press("w") && !press("\u{7f}"))
        editor.modal = nil
        _ = NSApplication.shared
        for responder: NSResponder in [NSTextView(), NSTextField(), NSSlider()] {
            precondition(!editor.handleShortcut(key("q"), firstResponder: responder))
            precondition(!editor.handleShortcut(key("K", [.shift, .command]), firstResponder: responder))
            precondition(!editor.handleShortcut(key("\u{F703}"), firstResponder: responder))
            precondition(!editor.handleShortcut(key("\u{7f}"), firstResponder: responder))
        }
        precondition(!press("q", .function) && !press("q", .command) && !press("K", .shift) && !press("b", .command))
        precondition(press("\u{7f}", repeating: true) && press("q", repeating: true))
        precondition(editor.busy.isEmpty && editor.frame == 18 && editor.shortcutNotice == nil)
        let unchanged = try JSONDecoder().decode(Project.self, from: await command(["show"]))
        precondition(unchanged.revision == saved.revision)
        print("Conflicts, cancel, persisted bindings, focus guards, repeats and blocked commands preserved the edit.")
        precondition(press("q"))
        try await waitForEdit()
        precondition(editor.selected?.inFrame == 21 && editor.frame == 15)
        precondition(editor.project?.sequence.clips.last?.startFrame == 24)
        loadingEditor.selection = saved.sequence.clips[1].id
        loadingEditor.seek(18)
        precondition(loadingEditor.handleShortcut(key("K", [.shift, .command])))
        try await waitForRejection("Conflict: Revision \(saved.revision) is out of date.", on: loadingEditor)
        precondition(loadingEditor.project?.revision == saved.revision + 1 && loadingEditor.selected?.inFrame == 21)
        print("A stale rebound Split surfaced the CLI conflict and reloaded the winning trim without retrying.")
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
        precondition(!press("b", .command) && press("K", [.shift, .command]))
        try await waitForEdit()
        precondition(editor.selected?.startFrame == 27 && editor.selected?.inFrame == 24)
        precondition(press("\u{7f}"))
        try await waitForEdit()
        precondition(editor.project?.sequence.audio.count == 1 && editor.selected?.end == 27)
        precondition(frameNumber("١٢") == 12 && frameNumber("۱۲") == 12)
        for draft in ["", "12x", "2.5", "1,000"] { precondition(frameNumber(draft) == nil) }
        editor.trimPending = true
        editor.edit("trim", ["id": id, "inFrame": 24, "outFrame": 24])
        try await waitForRejection("Out frame")
        precondition(editor.trimPending && editor.selected?.inFrame == 12)
        editor.edit("trim", ["id": id, "inFrame": 13, "outFrame": 24])
        try await waitForEdit()
        precondition(!editor.trimPending && editor.selected?.inFrame == 13)
        print("Rejected timing stayed pending until the corrected edit saved.")
        precondition(press("e", .command))
        try await waitForEdit()
        precondition(editor.exported?.deletingLastPathComponent().lastPathComponent == "Final Edits")
        editor.modal = .shortcuts
        try editor.saveShortcuts(ShortcutDraft().keys)
        let reset = Editor(preferences: preferences)
        precondition(reset.shortcuts == Shortcuts() && editor.shortcuts == reset.shortcuts)
        let afterReset = try JSONDecoder().decode(Project.self, from: await command(["show"]))
        precondition(afterReset.revision == editor.project?.revision && !editor.handleShortcut(key("K", [.shift, .command])))
        let duplicate = try JSONEncoder().encode([EditorAction.split: KeyChord("q")])
        preferences.set(duplicate, forKey: "keyboardShortcuts.v1")
        let recovered = Editor(preferences: preferences)
        precondition(recovered.shortcuts == Shortcuts() && recovered.problem?.contains("same shortcut") == true)
        print("Frame stepping, protected inputs, video and audio trims, split, delete and export passed.")

        let name = "mix"
        editor.run(["new", name, "--shape", "square"], "Creating project")
        try await waitForEdit()
        precondition(editor.project?.name == name && editor.project?.cuts.isEmpty == true && editor.preview == nil)
        blocked(" ", because: "Add a clip")
        blocked("e", .command, because: "video clip")
        editor.run(["import", name, library.appending(path: "blue.mp4").path, "--rev", "0", "--actor", "Editor"], "Importing")
        try await waitForEdit()
        let imported = try JSONDecoder().decode(Project.self, from: await command(["show"]))
        precondition(imported.name == name && imported.cuts.first?.frames == 30 && imported.revision == 1)
        let media = try imported.file(imported.cuts[0].file)
        let held = media.appendingPathExtension("held")
        try FileManager.default.moveItem(at: media, to: held)
        editor.refresh(force: true)
        blocked("e", .command, because: "Missing media: blue")
        editor.refresh()
        try FileManager.default.moveItem(at: held, to: media)
        precondition(editor.shortcutNotice?.contains("Missing media: blue") == true && !editor.readyForCommand)
        editor.refresh()
        precondition(editor.shortcutNotice == nil && editor.readyForCommand && editor.project?.revision == imported.revision)
        print("Sync stayed paused across unchanged project reads until the missing media returned.")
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

        let failed = AVPlayerItem(url: held)
        editor.preview = Preview(item: failed, sound: [:])
        editor.player.replaceCurrentItem(with: failed)
        for _ in 0..<200 where failed.status == .unknown { try await Task.sleep(for: .milliseconds(25)) }
        editor.tick()
        precondition(failed.status == .failed && editor.problem != nil)
        editor.problem = nil
        blocked(" ", because: "reopen")
        editor.run(["select", name], "Opening")
        try await waitForEdit()
        precondition(editor.preview?.item !== failed && editor.shortcutNotice == nil && press(" "))
        _ = try await playbackTime(after: 0.05)
        editor.pause()
        print("Reopening the same project rebuilt a failed player item and restored playback.")

        guard let audio = editor.selected else { throw Problem("Expected the short sound.") }
        editor.edit("add", ["source": imported.cuts[0].id])
        try await waitForEdit()
        editor.edit("move", ["id": audio.id, "start": 30])
        try await waitForEdit()
        editor.seek(30)
        precondition(editor.selected?.startFrame == editor.frame && editor.frame == editor.project?.sequence.length)
        blocked("b", .command, because: "Move it earlier")

        for _ in 0..<2 {
            editor.edit("add", ["source": imported.cuts[0].id])
            try await waitForEdit()
        }
        guard let timeline = editor.project else { throw Problem("Missing deletion fixture") }
        let clips = timeline.sequence.clips
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80),
                              styleMask: .borderless, backing: .buffered, defer: true)
        let field = NSTextView(frame: window.contentLayoutRect)
        window.contentView = field
        precondition(window.makeFirstResponder(field))
        let delete = key("", code: 51), forward = key("", .function, code: 117)
        precondition(!editor.handleShortcut(delete, firstResponder: window.firstResponder))
        editor.trimPending = true
        editor.selectClip(clips[1], in: window)
        editor.removeSelected(pointer: true)
        precondition(editor.selection == audio.id && editor.trimPending && window.firstResponder === field)
        precondition(editor.busy.isEmpty && editor.shortcutNotice?.contains("Apply timing") == true)
        editor.trimPending = false
        editor.selectClip(clips[1], in: window)
        precondition(window.firstResponder !== field && editor.selection == clips[1].id && editor.frame == 30)
        editor.seek(35)

        let gain = #"{"id":"\#(audio.id)","percent":55}"#
        _ = try await command(["edit", name, "volume", gain, "--rev", "\(timeline.revision)"])
        editor.removeSelected(pointer: true)
        try await waitForRejection("Conflict: Revision \(timeline.revision) is out of date.")
        precondition(editor.project?.revision == timeline.revision + 1 && editor.pointerRemovalRevision == nil)
        precondition(editor.project?.sequence.clips.map(\.id) == clips.map(\.id) && editor.selection == clips[1].id)
        precondition(editor.project?.sequence.audio.first?.percent == 55)
        loadingEditor.refresh()
        try await waitForEdit(loadingEditor)
        loadingEditor.selection = clips[1].id

        precondition(editor.handleShortcut(delete, firstResponder: window.firstResponder))
        try await waitForEdit()
        precondition(editor.project?.sequence.clips.map(\.id) == [clips[0].id, clips[2].id])
        precondition(editor.selection == clips[2].id && editor.frame == 30 && editor.pointerRemovalRevision == nil)
        precondition(press("\u{7f}", repeating: true) && editor.busy.isEmpty)
        editor.removeSelected(pointer: true)
        try await waitForEdit()
        precondition(editor.selection == clips[0].id && editor.frame == 0)
        precondition(editor.pointerRemovalRevision == timeline.revision + 3)
        loadingEditor.refresh()
        try await waitForEdit(loadingEditor)
        precondition(loadingEditor.selection == nil && loadingEditor.pointerRemovalRevision == nil)

        var rebound = editor.shortcuts
        try rebound.assign(KeyChord("d", .option), to: .remove)
        try editor.saveShortcuts(rebound)
        precondition(!editor.handleShortcut(delete) && !editor.handleShortcut(forward) && !press("\u{7f}"))
        precondition(press("d", .option))
        try await waitForEdit()
        precondition(press("d", .option, repeating: true) && editor.busy.isEmpty && editor.shortcutNotice == nil)
        precondition(editor.selection == nil && editor.pointerRemovalRevision == nil)
        blocked("d", .option, because: "Select a clip")
        let remaining = try JSONDecoder().decode(Project.self, from: await command(["show"]))
        precondition(remaining.sequence.clips.isEmpty && remaining.sequence.audio.map(\.id) == [audio.id])
        precondition(remaining.sequence.audio.first?.percent == 55 && remaining.cuts.map(\.id) == timeline.cuts.map(\.id))
        try editor.saveShortcuts(Shortcuts())

        let addSound = #"{"source":"\#(sound.id)"}"#
        _ = try await command(["edit", name, "add", addSound, "--rev", "\(remaining.revision)"])
        editor.refresh()
        try await waitForEdit()
        precondition(editor.selection == nil && editor.project?.sequence.audio.count == 2)
        let slider = NSSlider()
        window.contentView = slider
        precondition(window.makeFirstResponder(slider) && window.firstResponder === slider)
        precondition(!editor.handleShortcut(forward, firstResponder: window.firstResponder))
        editor.selectClip(remaining.sequence.audio[0], in: window)
        precondition(editor.selection == audio.id && editor.handleShortcut(forward, firstResponder: window.firstResponder))
        try await waitForEdit()
        precondition(editor.project?.sequence.audio.count == 1 && editor.selected?.id != audio.id && editor.selected?.startFrame == 0)
        precondition(press("\u{F728}", .function))
        try await waitForEdit()
        precondition(editor.project?.sequence.all.isEmpty == true && editor.selection == nil && editor.preview == nil)
        editor.edit("restore", ["revision": timeline.revision + 1])
        try await waitForEdit()
        precondition(editor.project?.sequence.clips.map(\.id) == clips.map(\.id) && editor.selected?.id == audio.id)
        print("Clip focus, stale removal, Delete, Forward Delete, remapping, same-track selection and History passed.")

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
