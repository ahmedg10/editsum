# Editsum

Editsum edits a local, 30 fps video timeline on macOS. The `video-edit` CLI
works from source. The [native editor](https://github.com/ahmedg10/editsum/issues/6)
will use the same project files.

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
