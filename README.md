# Editsum

Editsum edits a local, 30 fps video timeline on macOS. The native editor and
the `video-edit` CLI share one project file. A change saved in either is
available to the other without an import or a separate sync service.

## Run from source

On an Apple silicon Mac, install the Xcode Command Line Tools for Python 3.9+
(`xcode-select --install` if needed). Titles use the macOS Arial Bold font.
From the repository root:

```sh
/usr/bin/python3 -m venv ~/.venvs/editsum
. ~/.venvs/editsum/bin/activate
python3 -m pip install 'Pillow==11.3.0' 'imageio-ffmpeg==0.6.0'
python3 -B check.py
```

The `imageio-ffmpeg` wheel includes FFmpeg. The check generates video and
sound in a temporary home, edits them and verifies two exports without opening
your projects. Activate the environment again in each new shell. From source,
`./video-edit` prints help; `open` requires the bundled app.

## Build the Mac app

Use an Apple silicon Mac running macOS 14 or later, with Swift 6.2+ and the
environment above active. From the repository root:

```sh
./build.sh
open ./Editsum.app
```

The script builds and ad hoc signs a local app. It refuses to overwrite an
existing path. Pass an unused output path such as `./build.sh ~/Desktop/Editsum.app`
to build elsewhere. The bundle contains the CLI, not Python or its packages.
It records the active interpreter's path so Finder can run it without your
shell. Keep the app local and rebuild if you move the environment.

Use **New project**, then **Import** or **Title**. Click **+** beside a source
to append video or place audio at the playhead. Drag on the ruler, then trim
or split the selected clip. **Export MP4** writes a new file to **Final Edits**.
**Help → Editsum Guide** opens the [offline guide](Guide.html).

Choose **Editsum → Keyboard Shortcuts** (⌘,) or **Shortcuts** in the bottom
bar. Select a binding, press the new keys, then **Save**. Esc stops recording;
**Cancel** discards all changes. **Restore Defaults** also takes effect on
Save. These preferences apply to all projects on this Mac, outside project
history.

Conflicts appear beside the key. If an editor command cannot run, check the
bottom bar for the reason and next step. Text fields, sliders and sheets keep
their own keyboard controls. Only frame and second steps repeat. Editsum
cannot diagnose a combination that macOS intercepts before it reaches the app.

Click a timeline clip, then press **Delete** or **Forward Delete** (the default
binding) or choose **Remove from timeline**. Apply or cancel unfinished timing
changes first. This removes one placement, not its source. Editsum selects the
next clip on the same track, then the previous one if needed. An empty track
leaves nothing selected. Use **History** to restore an earlier revision.

The app checks for saved edits about every 350 ms and on activation. It waits
while you adjust volume, edit timing or use a sheet. If another edit wins,
review the refreshed project before trying again. Volume and mute update the
player mix in place; timing changes rebuild the preview. Playback and selection
stay local. AVFoundation must support the source codec for preview; FFmpeg
renders the export. With the environment active, use
`./Editsum.app/Contents/Resources/video-edit open NAME` to open a named project.

To test the native editor and CLI together without using your projects:

```sh
work=$(mktemp -d)
swiftc -swift-version 6 -target arm64-apple-macosx14.0 -D SYNC_CHECK \
  -parse-as-library Project.swift Shortcuts.swift Check.swift -o "$work/sync-check"
python3 -B check.py "$work/sync-check"
codesign --verify --strict --deep ./Editsum.app
```

The runner uses generated media in the check's temporary home and isolated
shortcut preferences. It exercises rebinding, blocked commands, playback,
delayed video, clip focus and removal, edits in both directions, stale saves,
history and export.

## Make a one-second movie

These commands create `~/Movies/Video Edit/Demo/` and put a title in its library:

```sh
./video-edit new Demo --shape square
./video-edit edit Demo title '{"text":"Hello","frames":30}' --rev 0
```

Replace `SOURCE_ID` with the returned `cuts[0].id`. Adding a placement leaves
the source intact. Each export writes a new MP4 in the project's `Final Edits/`.

```sh
./video-edit edit Demo add '{"source":"SOURCE_ID"}' --rev 1
./video-edit export Demo --rev 2
```

`./video-edit show Demo` reads `project.v2`. Use its current `revision` for
`--rev` on `import`, `edit` and `export`. A stale request exits with code 3:
read the project again before retrying. Saves replace the file atomically.
Use `list` to find projects, `select Demo` to switch and `watch Demo` to follow
changes. Ctrl+C ends `watch` normally; other interrupted commands exit with
code 130. `history Demo` lists earlier revisions. To restore revision 1 as
revision 3, run `./video-edit edit Demo restore '{"revision":1}' --rev 2`.

`import Demo PATH` copies a source into the library. Use `add` to reuse it,
optionally with `start` for audio. For other edits, pass the placement `id`
from `sequence.clips` or `sequence.audio`, not the source ID. `trim` takes
source frames `inFrame` and `outFrame` (end exclusive); `split` takes a timeline
`frame`. `move` takes a zero-based video `index` or audio `start` frame.
`volume` takes `percent` (0 to 100), `mute` takes `muted` (true or false), and
`remove` drops only the placement.

## Contribution workflow

Start with a [GitHub issue](https://github.com/ahmedg10/editsum/issues). Ask for
missing acceptance criteria, then split the work into small, reviewable PRs.
For dependent changes, use `p-stack <issue URLs in dependency order>` in Copilot
chat to invoke the built-in `pr-stack` workflow.

The [repository instructions](AGENTS.md) require Ponytail in full mode on every
change, review and PR. Emil Kowalski's guidance applies only to UI and motion.
The [PR template](.github/PULL_REQUEST_TEMPLATE.md) records the issue,
architecture impact, sanitized screenshot, checks and remaining risk.

Before each push, ask a separate read-only agent to review the exact commits
and evidence. Stop on **Block**. The [opt-in Git hook](.githooks/pre-push)
checks the verdict against the fetched base, local HEAD and outgoing commit.
It cannot authenticate a reviewer or prove tests ran. It installs nothing and
calls no review service. Run `sh tests/pre-push.sh` to exercise the hook against
a disposable local remote.

[MIT license](LICENSE)
