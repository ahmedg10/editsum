import SwiftUI
import AVKit

@main
struct VideoEdit: App {
    @State private var editor = Editor()
    @State private var keyMonitor: Any?
    var body: some Scene {
        Window("Editsum", id: "editor") {
            Workspace(editor: editor)
                .frame(minWidth: 980, minHeight: 690)
                .onAppear {
                    editor.refresh()
                    guard keyMonitor == nil else { return }
                    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [editor] event in
                        guard let window = event.window ?? NSApp.keyWindow, window.isKeyWindow, window.isMainWindow,
                              window.attachedSheet == nil, NSApp.modalWindow == nil
                        else { return event }
                        return editor.handleShortcut(event, firstResponder: window.firstResponder) ? nil : event
                    }
                }
                .onReceive(Timer.publish(every: 0.35, on: .main, in: .common).autoconnect()) { _ in editor.refresh() }
                .onReceive(Timer.publish(every: 1/30, on: .main, in: .common).autoconnect()) { _ in editor.tick() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in editor.refresh() }
                .onDisappear {
                    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
                    keyMonitor = nil
                    editor.pause()
                }
        }
        .defaultSize(width: 1260, height: 820)
        .commands {
            CommandGroup(after: .appSettings) {
                Button("Keyboard Shortcuts…") { editor.modal = .shortcuts }
                    .keyboardShortcut(",").disabled(!editor.canOpenPanel)
            }
            // Show the bindings without registering a second route around the focus and repeat guards.
            CommandGroup(replacing: .newItem) {
                Button("New Project… (\(editor.shortcuts[.newProject].description))") { editor.modal = .new }
                    .disabled(!editor.canOpenPanel)
                Button("Import Media… (\(editor.shortcuts[.importMedia].description))") { editor.importFile() }
                    .disabled(editor.project == nil || !editor.readyForCommand)
                Button("Export MP4 to Final Edits (\(editor.shortcuts[.export].description))") { editor.exportMovie() }
                    .disabled(!editor.canExport)
            }
            CommandGroup(after: .pasteboard) {
                Button("Split at Playhead (\(editor.shortcuts[.split].description))") { editor.cut(.split) }
                    .disabled(!editor.canCut)
            }
            CommandGroup(replacing: .help) {
                Button("Editsum Guide") { editor.guide() }
            }
        }
    }
}

extension Editor {
    func guide() {
        guard let url = Bundle.main.url(forResource: "Guide", withExtension: "html"),
              NSWorkspace.shared.open(url) else { problem = "Could not open the guide."; return }
    }

    func showFinalEdits() {
        guard let project else { return }
        do {
            let folder = try project.file("Final Edits")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard NSWorkspace.shared.open(folder) else { throw Problem("Could not open Final Edits in Finder.") }
        } catch { problem = error.localizedDescription }
    }
}

struct Workspace: View {
    @Bindable var editor: Editor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 0) {
            if let project = editor.project {
                HStack(spacing: 0) {
                    Bin(editor: editor, project: project).frame(width: 244)
                    Divider()
                    Monitor(editor: editor, project: project)
                    Divider()
                    VStack(alignment: .leading) {
                        if let row = editor.selected, let source = project.source(row) {
                            Inspector(editor: editor, project: project, row: row, source: source)
                                .id("\(project.name):\(row.id):\(project.revision)")
                        } else {
                            ContentUnavailableView("No clip selected", systemImage: "slider.horizontal.3",
                                description: Text(project.sequence.all.isEmpty
                                    ? "Add a clip from the library to begin." : "Select a clip on the timeline."))
                        }
                    }
                    .frame(width: 248).frame(maxHeight: .infinity)
                }
                Divider()
                Timeline(editor: editor, project: project)
                    .frame(height: min(316, 218 + CGFloat(max(0, project.sequence.audio.count - 1)) * 48))
            } else {
                ContentUnavailableView {
                    Label("Your first project", systemImage: "film.stack")
                } description: {
                    Text("Create a local project, then add footage, titles and audio.")
                } actions: {
                    Button("New project") { editor.modal = .new }.buttonStyle(.borderedProminent)
                        .help("New project (\(editor.shortcuts[.newProject].description))")
                }
            }
            Divider()
            HStack {
                if let message = editor.shortcutNotice {
                    ShortcutNotice(message: message).layoutPriority(1)
                    Button("Dismiss shortcut message", systemImage: "xmark.circle.fill") { editor.blockedShortcut = nil }
                        .labelStyle(.iconOnly).buttonStyle(.plain).help("Dismiss shortcut message")
                } else if let warning = editor.syncProblem {
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if editor.pendingUpdate {
                    Label("New edit waiting · Finish or cancel your current edit to refresh", systemImage: "arrow.triangle.2.circlepath")
                } else {
                    if !editor.busy.isEmpty {
                        ProgressView().controlSize(.small)
                        Text(editor.busy)
                    } else if let project = editor.project {
                        Label("Saved on Mac · r\(project.revision)", systemImage: "checkmark.circle")
                    }
                    ZStack {
                        if editor.busy.isEmpty, let change = editor.project?.lastEdit {
                            Text("\(change.actor): \(change.summary)").lineLimit(1).foregroundStyle(.secondary)
                                .transition(.opacity)
                        }
                    }
                    .animation(!reduceMotion && editor.pointerRemovalRevision != nil
                        ? .timingCurve(0.23, 1, 0.32, 1, duration: 0.16) : nil, value: editor.pointerRemovalRevision)
                }
                Spacer()
                if let exported = editor.exported, editor.shortcutNotice == nil {
                    Button("Show \(exported.lastPathComponent)") {
                        NSWorkspace.shared.activateFileViewerSelecting([exported])
                    }.buttonStyle(.link)
                }
                if editor.project != nil {
                    Button("Final Edits", systemImage: "folder") { editor.showFinalEdits() }
                        .buttonStyle(.link).help("Open this project’s exported movies in Finder")
                }
                Button("Shortcuts", systemImage: "keyboard") { editor.modal = .shortcuts }
                    .buttonStyle(.link).disabled(!editor.canOpenPanel).help("Keyboard Shortcuts (⌘,)")
                Button("Guide") { editor.guide() }.buttonStyle(.link)
            }.font(.callout).padding(.horizontal, 16).frame(minHeight: 34)
        }
        .navigationTitle(editor.project?.name ?? "Editsum")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Menu("Projects", systemImage: "folder") {
                    ForEach(editor.projects, id: \.self) { name in
                        Button { editor.run(["select", name], "Opening") } label: {
                            if editor.project?.name == name { Label(name, systemImage: "checkmark") }
                            else { Text(name) }
                        }
                    }
                    Divider()
                    Button("New project… (\(editor.shortcuts[.newProject].description))") { editor.modal = .new }
                    Button("Show in Finder") {
                        NSWorkspace.shared.open(library.appending(path: editor.project?.name ?? ""))
                    }
                }.disabled(!editor.busy.isEmpty || editor.trimPending)
            }
            ToolbarItem {
                Button("New project", systemImage: "plus") { editor.modal = .new }
                    .disabled(!editor.canOpenPanel)
                    .help("New project (\(editor.shortcuts[.newProject].description))")
            }
            if let project = editor.project {
                ToolbarItem {
                    Button("History", systemImage: "clock.arrow.circlepath") { editor.run(["history", project.name], "Reading history") }
                        .disabled(!editor.busy.isEmpty || editor.trimPending)
                }
                ToolbarItem {
                    Button("Export MP4", systemImage: "square.and.arrow.up") { editor.exportMovie() }
                        .labelStyle(.titleAndIcon).disabled(!editor.canExport)
                        .help("Export a new movie to Final Edits (\(editor.shortcuts[.export].description))")
                }
            }
        }
        .sheet(item: $editor.modal) { panel in
            if panel == .history { History(editor: editor) }
            else if panel == .shortcuts { ShortcutSettings(editor: editor, draft: ShortcutDraft(keys: editor.shortcuts)) }
            else { Entry(editor: editor, panel: panel) }
        }
        .alert("Editsum", isPresented: Binding(get: { editor.problem != nil }, set: { if !$0 { editor.problem = nil } })) {
            Button("OK") { editor.problem = nil }
        } message: { Text(editor.problem ?? "") }
    }
}

struct Poster: View {
    let project: Project
    let source: Source
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fit) }
            else { Image(systemName: source.audioOnly ? "waveform" : "film").font(.title2).foregroundStyle(.secondary) }
        }
        .frame(width: 46, height: 52).background(.quaternary, in: .rect(cornerRadius: 4))
        .task(id: source.file) {
            image = nil
            guard !source.audioOnly, let url = try? project.file(source.file) else { return }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 140, height: 140)
            if let result = try? await generator.image(at: time(source.frames * 2 / 3)), !Task.isCancelled {
                image = NSImage(cgImage: result.image, size: .zero)
            }
        }
    }
}

struct Bin: View {
    let editor: Editor
    let project: Project
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Library").font(.headline)
                Spacer()
                Button("Title", systemImage: "textformat") { editor.modal = .title }
                Button("Import", systemImage: "square.and.arrow.down") { editor.importFile() }
                    .help("Import media (\(editor.shortcuts[.importMedia].description))")
            }.padding(.horizontal, 12).padding(.top, 16)
            if project.cuts.isEmpty {
                ContentUnavailableView("No media yet", systemImage: "photo.on.rectangle",
                    description: Text("Import a video, photo or audio file, or create a title."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(project.cuts) { source in
                            HStack(spacing: 10) {
                                Poster(project: project, source: source)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(source.label).fontWeight(.medium).lineLimit(2).truncationMode(.middle)
                                    Text("\(source.audioOnly ? "Audio" : "Video") · \(clock(source.frames))")
                                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Button {
                                    editor.edit("add", ["source": source.id, "start": editor.frame], after: .select)
                                } label: { Image(systemName: "plus.circle").font(.title3) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Add \(source.label)")
                                .help(source.audioOnly ? "Add at playhead" : "Append to video")
                            }
                        }
                    }.padding(.horizontal, 12)
                }
            }
            Spacer(minLength: 0)
            Text("Video appends at the end. Audio starts at the playhead.")
                .font(.callout).foregroundStyle(.secondary).padding(12)
        }
        .background(.bar)
        .disabled(!editor.busy.isEmpty || editor.trimPending)
    }
}

struct Monitor: View {
    let editor: Editor
    let project: Project
    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Color.black
                if editor.loading { ProgressView().colorScheme(.dark) }
                else if project.sequence.clips.isEmpty {
                    Text(project.sequence.audio.isEmpty ? "Add a clip to begin" : "Audio preview · Add video to export")
                        .foregroundStyle(.white)
                } else { PlayerSurface(player: editor.player) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Text(clock(editor.frame)).monospacedDigit().frame(width: 80)
                Spacer()
                Button("Start", systemImage: "backward.end.fill") { editor.seek(0) }
                Button("Previous frame", systemImage: "backward.frame.fill") { editor.step(-1) }
                    .help("Previous frame (\(editor.shortcuts[.previousFrame].description)) or second (\(editor.shortcuts[.previousSecond].description))")
                Button(editor.playing ? "Pause" : "Play", systemImage: editor.playing ? "pause.fill" : "play.fill") {
                    editor.toggle()
                }.font(.title2).help("Play or pause (\(editor.shortcuts[.play].description))")
                Button("Next frame", systemImage: "forward.frame.fill") { editor.step(1) }
                    .help("Next frame (\(editor.shortcuts[.nextFrame].description)) or second (\(editor.shortcuts[.nextSecond].description))")
                Spacer()
                Text(clock(project.sequence.length)).monospacedDigit().foregroundStyle(.secondary).frame(width: 80)
            }.labelStyle(.iconOnly).buttonStyle(.plain).padding(.bottom, 10).disabled(editor.preview == nil)
        }
    }
}

struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }
}

struct Inspector: View {
    let editor: Editor
    let project: Project
    let row: Clip
    let source: Source
    @State private var volume = 100.0
    @State private var start = ""
    @State private var first = ""
    @State private var last = ""
    func reset() {
        first = frameFormat.format(row.inFrame)
        last = frameFormat.format(row.outFrame)
        start = frameFormat.format(row.startFrame)
        volume = Double(row.percent)
        editor.trimPending = false
    }
    func input(_ label: String, _ value: Binding<String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            // Keep even a partially typed number pending before focus can leave the field.
            TextField(label, text: Binding(get: { value.wrappedValue }, set: {
                value.wrappedValue = $0
                editor.trimPending = frameNumber(first) != row.inFrame || frameNumber(last) != row.outFrame ||
                    frameNumber(start) != row.startFrame
            })).labelsHidden().multilineTextAlignment(.trailing).frame(width: 86)
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(source.label).font(.headline).lineLimit(2)
                Text("\(clock(row.length)) · \(source.audioOnly ? "Audio" : "Video")")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Text("Clip ID: \(row.id)").textSelection(.enabled).font(.caption).foregroundStyle(.secondary)
                if source.hasAudio == true {
                    HStack {
                        Text("Volume").fontWeight(.medium)
                        Spacer()
                        Text("\(Int(volume))%").monospacedDigit()
                    }
                    Slider(value: Binding(get: { volume }, set: { value in
                        volume = value
                        editor.preview?.mix(project, adjusting: row.id, gain: Float(value / 100))
                    }), in: 0...100, step: 1) { Text("Volume") } onEditingChanged: { active in
                        editor.adjusting = active
                        if !active && Int(volume) != row.percent {
                            editor.edit("volume", ["id": row.id, "percent": Int(volume)])
                        }
                    }.labelsHidden().disabled(editor.trimPending)
                    HStack {
                        Button(row.muted == true ? "Unmute" : "Mute", systemImage: row.muted == true ? "speaker.slash.fill" : "speaker.wave.2") {
                            editor.edit("mute", ["id": row.id, "muted": row.muted != true])
                        }
                        Spacer()
                        Button("Reset") { editor.edit("volume", ["id": row.id, "percent": 100]) }
                    }.disabled(editor.trimPending)
                } else { Label("Silent clip", systemImage: "speaker.slash").foregroundStyle(.secondary) }
                Divider()
                Text("Timing in frames").fontWeight(.medium)
                if source.audioOnly { input("Starts at", $start) }
                input("In", $first)
                input("Out", $last)
                if editor.trimPending {
                    Text("Apply timing or choose Cancel before changing clips.").font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("Cancel") { reset(); editor.refresh() }
                        Button("Apply timing") {
                            guard let first = frameNumber(first), let last = frameNumber(last), let start = frameNumber(start) else {
                                editor.problem = "Enter frame numbers using digits only, or choose Cancel to restore the saved timing."
                                return
                            }
                            editor.edit("trim", ["id": row.id, "inFrame": first, "outFrame": last, "start": start])
                        }.buttonStyle(.borderedProminent)
                    }
                } else {
                    Text("Source: \(source.frames) frames · 30 fps").font(.caption).foregroundStyle(.secondary)
                }
                if source.audioOnly && row.end > project.sequence.length {
                    Text("Audio beyond the video end won’t export.").foregroundStyle(.orange).font(.callout)
                }
                Divider()
                Button("Save as new clip…", systemImage: "plus.rectangle.on.rectangle") { editor.modal = .clip }
                    .disabled(editor.trimPending)
                Button("Remove from timeline", systemImage: "minus.circle") {
                    editor.removeSelected(pointer: NSApp.currentEvent?.type == .leftMouseUp)
                }
                .disabled(editor.trimPending).help("Remove this placement, keeping the source (\(editor.shortcuts[.remove].description))")
            }.padding(16)
        }
        .onAppear { reset() }
        .disabled(!editor.busy.isEmpty)
    }
}

struct Timeline: View {
    let editor: Editor
    let project: Project
    var seq: SequenceData { project.sequence }
    var index: Int? { seq.clips.firstIndex { $0.id == editor.selection } }
    var span: Int { max(1, seq.length, seq.audio.map(\.end).max() ?? 0) }
    func ruler(_ scale: CGFloat, viewport: CGFloat) -> some View {
        let step = max(30, Int(ceil(85 / (scale * 30))) * 30)
        let spacing = CGFloat(step) * scale
        let count = (span - 1) / step + 1
        return GeometryReader { area in
            let left = max(0, -area.frame(in: .scrollView).minX)
            let first = min(count, Int(left / spacing))
            let end = min(count, first + Int(ceil(viewport / spacing)) + 1)
            ForEach(first..<end, id: \.self) { tick in
                Text(clock(tick * step)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(height: 29).offset(x: CGFloat(tick) * spacing)
            }
        }
    }

    func lane(_ row: Clip, _ scale: CGFloat) -> some View {
        let selected = editor.selection == row.id
        let src = project.source(row)
        let width = max(1, CGFloat(row.length) * scale)
        return Button {
            editor.selectClip(row, in: NSApp.currentEvent?.window ?? NSApp.keyWindow)
        } label: {
            ZStack(alignment: .leading) {
                Rectangle().fill(selected ? Color.accentColor : Color.secondary.opacity(0.18))
                if let src, let path = src.waveform, let url = try? project.file(path), let image = NSImage(contentsOf: url) {
                    Image(nsImage: image).renderingMode(.template).resizable()
                        .frame(width: CGFloat(src.frames)*scale, height: 19)
                        .foregroundStyle(selected ? .white : Color.primary)
                        .opacity(row.muted == true ? 0.12 : 0.75)
                        .offset(x: -CGFloat(row.inFrame)*scale, y: 10)
                }
                Text((src?.label ?? row.cut) + (src?.hasAudio == true ? (row.muted == true ? " · Muted" : " · \(row.percent)%") : ""))
                    .font(.callout.weight(.medium)).lineLimit(1).padding(.horizontal, 8)
                    .frame(width: width, alignment: .leading).foregroundStyle(selected ? .white : Color.primary)
                    .offset(y: src?.hasAudio == true ? -9 : 0)
            }.frame(width: width, height: 44, alignment: .leading).clipShape(.rect(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help("\(src?.label ?? row.cut) · \(clock(row.startFrame)) – \(clock(row.end))")
        .offset(x: CGFloat(row.startFrame) * scale)
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Timeline").font(.headline)
                Text("\(seq.width) × \(seq.height) · 30 fps").foregroundStyle(.secondary).font(.callout)
                Spacer()
                if let row = editor.selected {
                    if let index {
                        Button("Earlier", systemImage: "arrow.left") { editor.edit("move", ["id":row.id, "index":index-1], after: .select) }
                            .disabled(index == 0)
                        Button("Later", systemImage: "arrow.right") { editor.edit("move", ["id":row.id, "index":index+1], after: .select) }
                            .disabled(index == seq.clips.count-1)
                    } else {
                        Button("Start at playhead") { editor.edit("move", ["id":row.id, "start":editor.frame]) }
                    }
                    Group {
                        Button("Trim start (\(editor.shortcuts[.trimStart].description))") { editor.cut(.trimStart) }
                            .help("Remove everything before the playhead in the selected clip")
                        Button("Trim end (\(editor.shortcuts[.trimEnd].description))") { editor.cut(.trimEnd) }
                            .help("Remove the playhead frame and everything after it in the selected clip")
                        Button("Split", systemImage: "scissors") { editor.cut(.split) }
                            .help("Split the selected clip at the playhead (\(editor.shortcuts[.split].description))")
                    }.disabled(!editor.canCut)
                }
            }
            GeometryReader { area in
                let width = max(area.size.width - 74, CGFloat(span) * 1.5)
                let scale = width / CGFloat(span)
                ScrollView([.horizontal, .vertical]) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Video").frame(height: 44)
                            ForEach(0..<max(1,seq.audio.count), id: \.self) { n in Text("A\(n+1)").frame(height: 44) }
                        }.font(.callout).foregroundStyle(.secondary).padding(.top, 33).frame(width: 56)
                        ZStack(alignment: .topLeading) {
                            VStack(alignment: .leading, spacing: 4) {
                                ruler(scale, viewport: area.size.width)
                                    .frame(width: width, height: 29).clipped().contentShape(Rectangle())
                                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in editor.seek(Int((value.location.x/scale).rounded())) })
                                    .accessibilityLabel("Scrub timeline")
                                    .help("Drag the playhead inside the selected clip to trim or split it")
                                ZStack(alignment: .leading) {
                                    ForEach(seq.clips) { lane($0, scale) }
                                }.frame(width: width, height: 44, alignment: .leading).background(.quaternary)
                                if seq.audio.isEmpty {
                                    Text("Add music, narration or effects from the library")
                                        .foregroundStyle(.secondary).padding(.horizontal, 12)
                                        .frame(width: width, height: 44, alignment: .leading).background(.quaternary)
                                } else {
                                    ForEach(seq.audio) { row in
                                        lane(row, scale).frame(width: width, alignment: .leading).background(.quaternary)
                                    }
                                }
                            }
                            Rectangle().fill(.red).frame(width: 2).offset(x: CGFloat(editor.frame)*scale).allowsHitTesting(false)
                        }
                    }
                }
            }
        }.padding(16).disabled(!editor.busy.isEmpty || editor.trimPending)
    }
}

struct Entry: View {
    let editor: Editor
    let panel: Editor.Panel
    @State private var name = ""
    @State private var shape = "portrait"
    @State private var seconds = 4
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(panel == .new ? "New project" : panel == .title ? "New title" : "Save as new clip").font(.title2.bold())
            TextField(panel == .title ? "Title text" : "Name", text: $name, axis: .vertical).lineLimit(1...4)
            if panel == .new {
                Picker("Frame", selection: $shape) {
                    Text("Portrait · 9:16").tag("portrait")
                    Text("Landscape · 16:9").tag("landscape")
                    Text("Portrait · 2:3").tag("classic")
                    Text("Square · 1:1").tag("square")
                }
            } else if panel == .title {
                Stepper("Duration: \(seconds) seconds", value: $seconds, in: 1...60)
            } else { Text("Renders just the selected clip and its own sound to the library.").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { editor.modal = nil }.keyboardShortcut(.cancelAction)
                Button(panel == .new ? "Create project" : "Save to library") {
                    let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    editor.modal = nil
                    if panel == .new { editor.run(["new", value, "--shape", shape], "Creating project") }
                    else if panel == .title { editor.edit("title", ["text":value, "frames":seconds*30]) }
                    else if let id = editor.selection { editor.edit("clip", ["id":id, "label":value]) }
                }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.frame(width: 360).padding(24)
    }
}

struct History: View {
    let editor: Editor
    var body: some View {
        VStack(alignment: .leading) {
            Text("Project history").font(.title2.bold())
            Text("Restore creates a new revision. Your original media stays put.").foregroundStyle(.secondary)
            List(editor.versions) { version in
                HStack {
                    Text("r\(version.revision)").monospacedDigit().foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text(version.summary)
                        Text(version.actor).foregroundStyle(.secondary).font(.caption)
                    }
                    Spacer()
                    if version.revision == editor.project?.revision { Text("Current").foregroundStyle(.secondary) }
                    else {
                        Button("Restore") {
                            editor.modal = nil
                            editor.edit("restore", ["revision":version.revision])
                        }
                    }
                }.padding(.vertical, 4)
            }
            HStack { Spacer(); Button("Done") { editor.modal = nil }.keyboardShortcut(.cancelAction) }
        }.frame(width: 500, height: 360).padding(20)
    }
}
