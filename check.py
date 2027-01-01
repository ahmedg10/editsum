import concurrent.futures
import errno
import json
import math
import os
import runpy
import shutil
import site
import subprocess
import sys
import tempfile
from array import array
from pathlib import Path
from unittest.mock import patch

import media
import projects as p


def audio(path):
    data, _ = media.run(media.source(path) + ["-vn", "-ar", "48000", "-ac", "1", "-f", "s16le", "-"])
    return array("h", data)


def red_channel(path):
    pixels, _ = media.run(media.source(path) + ["-vf", "scale=1:1", "-pix_fmt", "rgb24",
                                               "-fps_mode:v", "passthrough", "-an", "-f", "rawvideo", "-"])
    return pixels[::3]


def level(samples, start, end):
    section = samples[round(start*48000):round(end*48000)]
    return math.sqrt(sum(v*v for v in section) / len(section))


def main(home):
    root = home.resolve() / "Movies/Video Edit"
    p.ROOT = root
    cli = Path(__file__).resolve().with_name("video-edit")
    env = dict(os.environ, HOME=str(home))
    env["PATH"] = os.pathsep.join((str(Path(sys.executable).parent), env["PATH"]))
    if site.ENABLE_USER_SITE:
        paths = (env.get("PYTHONPATH"), site.getusersitepackages())
        env["PYTHONPATH"] = os.pathsep.join(filter(None, paths))

    def run(*args):
        return subprocess.check_output([cli, *args], env=env, text=True)

    assert "usage:" in run()
    opened = subprocess.run([cli, "open"], env=env, text=True, capture_output=True)
    assert opened.returncode == 2 and "bundled" in opened.stderr
    name = "New project"
    doc = json.loads(run("new", name, "--shape", "classic"))
    assert run("list").splitlines() == [name] and json.loads(run("show")) == doc
    with patch.object(sys, "argv", [str(cli), "export", name, "--rev", "0"]), \
            patch.object(p, "export", side_effect=KeyboardInterrupt):
        try:
            runpy.run_path(str(cli), run_name="__main__")
        except SystemExit as exc:
            assert exc.code == 130
        else:
            raise AssertionError("Interrupted export reported success")
    finals = root/name/"Final Edits"
    assert finals.is_dir()
    finals.rmdir()  # Existing projects predate the export folder.

    def edit(action, **changes):
        nonlocal doc
        doc = p.edit(name, doc["revision"], "Editor", action, changes)
        return doc["lastEdit"]["clip"]

    def add(file, start=0):
        nonlocal doc
        with file.open("rb") as stream:
            doc = p.edit(name, doc["revision"], "CLI", "import", {"filename": file.name}, stream)
        return edit("add", source=doc["cuts"][-1]["id"], start=start)

    tone, video = root/"music.wav", root/"blue.mp4"
    media.run(["-f","lavfi","-i","sine=frequency=330:duration=2",str(tone)])
    with patch.object(p, "atomic", side_effect=OSError(errno.ENOSPC, "Disk full")):
        try:
            add(tone)
        except OSError as exc:
            assert exc.errno == errno.ENOSPC
        else:
            raise AssertionError("Failed import reported success")
    assert p.load(name) == doc and not any((root/name/"assets").glob("*/*"))

    # Video starts a third of a second late. The white flash and tone both start at 0.5 s.
    media.run(["-itsoffset", "0.333333", "-f", "lavfi", "-i",
               "color=blue:s=320x480:r=24,trim=end_frame=16,drawbox=color=white:t=fill:enable='gte(n,4)'",
               "-f", "lavfi", "-i", "sine=frequency=330:duration=0.5,adelay=500:all=1",
               "-fps_mode:v", "passthrough", "-c:v", "libx264", "-c:a", "aac", str(video)])
    v = add(video)
    assert doc["cuts"][0]["hasAudio"] and p.duration(doc) == 30
    sync = root/"sync.mp4"
    media.render(root/name, doc, sync)
    red, samples = red_channel(sync), audio(sync)
    assert red[14] < 20 and red[15] > 200
    assert level(samples, .45, .49) < 5 and level(samples, .51, .55) > 1000
    # A reader holding the previous file must still see the complete old revision.
    with (root/name/"project.v2").open("rb") as snapshot:
        previous = doc
        edit("mute", id=v, muted=True)
        assert json.load(snapshot) == previous and p.load(name) == doc
    edit("title", text="Two", frames=30)
    v2 = edit("add", source=doc["cuts"][-1]["id"])
    edit("move", id=v2, index=0)
    right = edit("split", id=v2, frame=15)
    edit("trim", id=right, inFrame=18, outFrame=30)
    assert p.find(doc,v)[2]["startFrame"] == 27 and p.duration(doc) == 57
    edit("clip", id=right, label="Excerpt")
    assert media.inspect(root/name/doc["cuts"][-1]["file"])["frames"] == 12
    a = add(tone, start=9)
    edit("trim", id=a, inFrame=6, outFrame=42, start=9)
    base = doc["revision"]
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        writes = [pool.submit(p.edit, name, base, actor, "volume", dict(id=a, percent=gain))
                  for actor, gain in (("AI", 25), ("Editor", 75))]
        errors = [w.exception() for w in writes]
    assert errors.count(None) == 1 and sum(isinstance(e, p.Conflict) for e in errors) == 1
    doc = p.load(name)
    assert doc["revision"] == base+1
    stale = subprocess.run([cli, "edit", name, "remove", json.dumps({"id": a}), "--rev", str(base)],
                           env=env, text=True, capture_output=True)
    assert stale.returncode == 3 and p.load(name) == doc
    edit("volume", id=a, percent=25)
    rev = doc["revision"]
    edit("remove", id=a)
    assert not doc["sequence"]["audio"]
    edit("restore", revision=rev)
    assert doc["revision"] == rev+2 and not p.find(doc,a)[2]["muted"]
    history = json.loads(run("history", name))
    assert [entry["revision"] for entry in history] == list(range(rev+2, -1, -1))
    for changes in (dict(id=a, percent=110), dict(id=a, percent=True)):
        try:
            edit("volume", **changes)
        except ValueError:
            assert p.load(name)["revision"] == rev+2
        else:
            raise AssertionError("Invalid volume accepted")
    movie = root/name/p.export(name, doc["revision"])
    assert movie.parent == finals and media.inspect(movie)["frames"] == 57
    # The pale title ends on frame 26; the blue clip starts on frame 27.
    red = red_channel(movie)
    assert red[26] > 200 and red[27] < 20
    another = root/name/p.export(name, doc["revision"])
    assert another.parent == finals and another != movie and movie.is_file()
    samples = audio(movie)
    assert level(samples, .04, .25) < 5 and level(samples, 1.60, 1.83) < 5
    ratio = level(samples, .4, 1.4)/level(audio(tone), .4, 1.4)
    assert .22 < ratio < .28, ratio
    print("57 video frames, timed music, embedded mute, volume ratio", round(ratio, 3))
    if len(sys.argv) == 2:
        # Use the app's real CLI lookup, but keep every subprocess in the test library.
        runner = shutil.copy2(sys.argv[1], home / "sync-check")
        (home / "video-edit").symlink_to(cli)
        subprocess.run([runner, root, a, str(doc["revision"])], env=env, check=True)
        saved = p.load(name)
        assert saved["lastEdit"]["actor"] == "Editor" and p.find(saved, a)[2]["volume"] == .65
        final = next(finals.glob(f'edit-r{saved["revision"]}-*.mp4'))
        assert media.inspect(final)["frames"] == 50 and media.inspect(movie)["frames"] == 57
        mix = p.load("mix")
        assert len(mix["cuts"]) == 2 and len(mix["sequence"]["clips"]) == 3
        assert [row["volume"] for row in mix["sequence"]["audio"]] == [.55]
        for cut, original in zip(mix["cuts"], (video, root/"short.wav")):
            assert (root/"mix"/cut["file"]).read_bytes() == original.read_bytes()
    if (root/name.lower()).is_dir():
        run("new", "Alpha")
        run("select", name.lower())
        assert json.loads(run("show"))["name"] == name


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        main(Path(tmp))
