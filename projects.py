import fcntl
import json
import os
import shutil
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

from PIL import Image, ImageOps

import media

ROOT = Path.home().resolve() / "Movies" / "Video Edit"
FINAL_EDITS = "Final Edits"
SIZES = {"portrait": (1080, 1920), "landscape": (1920, 1080), "classic": (1080, 1620),
         "square": (1080, 1080)}


class Conflict(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise ValueError(message)


def number(value, lo, hi, label, integer=True):
    require(type(value) in ((int,) if integer else (float, int)) and lo <= value <= hi,
            f"{label} must be between {lo} and {hi}.")
    return value


def text(value, limit=100):
    require(isinstance(value, str) and 0 < len(value.strip()) <= limit,
            f"Enter 1 to {limit} characters.")
    return value.strip()


def folder(name):
    require(text(name) == name and not name.startswith((".", "-")) and not any(
        c in "/\\:" or ord(c) < 32 for c in name), "Use a single project name, not a path.")
    path = ROOT / name
    require(not path.is_symlink(), "Project links are not supported.")
    return path


def local(base, relative):
    path = base / relative
    require(path.resolve() == path and path.is_relative_to(base) and ".." not in path.parts,
            "Only files inside this project are allowed.")
    return path


def atomic(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        try:
            tmp.write(data)
            tmp.flush()
            os.fsync(tmp.fileno())
            os.replace(tmp.name, path)
        finally:
            Path(tmp.name).unlink(missing_ok=True)


def encode(doc):
    return (json.dumps(doc, ensure_ascii=False, indent=2, allow_nan=False) + "\n").encode()


def names():
    return sorted((p.name for p in ROOT.iterdir() if not p.name.startswith(".")
                   and not p.is_symlink() and (p / "project.v2").is_file()), key=str.casefold)


def latest():
    projects = names()
    path = ROOT / ".latest"
    if path.exists():
        name = path.read_text()
        if name in projects:
            return name
    return projects[0] if projects else ""


def remember(name):
    projects = names()
    if name not in projects:
        path = folder(name)
        name = next((n for n in projects if path.samefile(ROOT / n)), None)
        require(name, "Project not found.")
    atomic(ROOT / ".latest", name.encode())


def create(name, shape):
    path = folder(name)
    w, h = SIZES[shape]
    seq = dict(width=w, height=h, fps=media.FPS, clips=[], audio=[])
    doc = dict(format="video-edit-draft", schemaVersion=1, name=name, revision=0,
               sequence=seq, cuts=[])
    try:
        path.mkdir(mode=0o700)
    except FileExistsError as exc:
        raise ValueError("That project or folder already exists.") from exc
    for sub in ("assets/imported", "assets/generated", "out", FINAL_EDITS):
        (path / sub).mkdir(parents=True)
    atomic(path / "project.v2", encode(doc))
    remember(name)
    return doc


def asset(doc, key):
    for item in doc["cuts"]:
        if item["id"] == key:
            return item
    raise ValueError(f"Unknown source: {key}")


def find(doc, key):
    for track in ("clips", "audio"):
        rows = doc["sequence"][track]
        for i, row in enumerate(rows):
            if row["id"] == key:
                return rows, i, row
    raise ValueError("Clip not found. Refresh the project and check the clip ID.")


def duration(doc):
    return sum(row["outFrame"] - row["inFrame"] for row in doc["sequence"]["clips"])


def validate(base, doc):
    seq = doc["sequence"]
    require(doc["format"] == "video-edit-draft" and doc["schemaVersion"] == 1
            and seq["fps"] == media.FPS and (seq["width"], seq["height"]) in SIZES.values(),
            "Unsupported project format, frame rate or size.")
    number(doc["revision"], 0, 2**53-1, "Revision")
    seen = set()
    for cut in doc["cuts"]:
        require(cut["id"] not in seen and cut.get("kind", "video") in ("video", "audio"),
                "Invalid or duplicate source.")
        seen.add(text(cut["id"]))
        text(cut["label"], 255)
        number(cut["frames"], 1, 2**31-1, "Source length")
        file = local(base, cut["file"])
        require(file.suffix.lower() in media.MEDIA and file.is_file(), f"Missing media: {cut['file']}")
    start = 0
    for track in ("clips", "audio"):
        for row in seq[track]:
            require(row["id"] not in seen, "Duplicate clip ID.")
            seen.add(text(row["id"]))
            cut = asset(doc, row["cut"])
            require((track == "audio") == (cut.get("kind") == "audio"), "Wrong track for this source.")
            number(row["inFrame"], 0, cut["frames"]-1, "In frame")
            number(row["outFrame"], row["inFrame"]+1, cut["frames"], "Out frame")
            number(row["startFrame"], 0, 2**31-1, "Start frame")
            number(row.get("volume", 1), 0, 1, "Gain", False)
            require(type(row.get("muted", False)) is bool, "Mute must be true or false.")
            if track == "clips":
                require(row["startFrame"] == start, "Video clips must be consecutive.")
                start += row["outFrame"] - row["inFrame"]


def load(name, rev=None):
    base = folder(name)
    path = "project.v2" if rev is None else f".history/{number(rev,0,2**53-1,'Revision')}.json"
    doc = json.loads(local(base, path).read_bytes())
    validate(base, doc)
    return doc


def check(doc, rev):
    if type(rev) is not int or rev != doc["revision"]:
        raise Conflict(f"Revision {rev} is out of date. Read revision {doc['revision']} before editing.")


def history(name):
    base = folder(name)
    doc = load(name)
    result = []
    for rev in range(doc["revision"], -1, -1):
        if rev != doc["revision"]:
            doc = json.loads(local(base, f".history/{rev}.json").read_bytes())
        result.append(dict(revision=rev, **doc.get("lastEdit", {"actor": "Local", "summary": "Initial cut"})))
    return result


def change(doc, action, data):
    seq = doc["sequence"]
    if action == "add":
        cut = asset(doc, data["source"])
        sound = cut.get("kind") == "audio"
        row = dict(id=uuid4().hex[:12], cut=cut["id"], inFrame=0, outFrame=cut["frames"],
                   startFrame=data.get("start", 0) if sound else duration(doc), volume=1, muted=False)
        seq["audio" if sound else "clips"].append(row)
        return "Added " + cut["label"], row["id"]
    rows, i, row = find(doc, data["id"])
    cut = asset(doc, row["cut"])
    label = cut["label"]
    selected = row["id"]
    if action == "volume":
        require(cut.get("hasAudio"), "This clip is silent. Add a sound from the library.")
        percent = number(data["percent"], 0, 100, "Volume")
        row["volume"] = percent / 100
        summary = f"{label} volume: {percent}%"
    elif action == "mute":
        require(cut.get("hasAudio"), "This clip has no audio.")
        row["muted"] = data["muted"]
        summary = ("Muted " if row["muted"] else "Unmuted ") + label
    elif action == "trim":
        row["inFrame"], row["outFrame"] = data["inFrame"], data["outFrame"]
        if rows is seq["audio"] and "start" in data:
            row["startFrame"] = data["start"]
        summary = "Trimmed " + label
    elif action == "split":
        at = number(data["frame"], row["startFrame"] + 1,
                    row["startFrame"] + row["outFrame"] - row["inFrame"] - 1, "Split frame")
        middle = row["inFrame"] + at - row["startFrame"]
        selected = uuid4().hex[:12]
        rows.insert(i + 1, dict(row, id=selected, startFrame=at, inFrame=middle))
        row["outFrame"] = middle
        summary = "Split " + label
    elif action == "move":
        if rows is seq["audio"]:
            row["startFrame"] = data["start"]
        else:
            rows.insert(number(data["index"], 0, len(rows)-1, "Index"), rows.pop(i))
        summary = "Moved " + label
    elif action == "remove":
        rows.pop(i)
        selected = rows[min(i, len(rows)-1)]["id"] if rows else None
        summary = "Removed " + label
    else:
        raise ValueError("Unknown edit.")
    start = 0
    for item in seq["clips"]:
        item["startFrame"] = start
        start += item["outFrame"] - item["inFrame"]
    return summary, selected


def make_asset(base, doc, action, data, stream, tmp):
    key = uuid4().hex[:12]
    size = (doc["sequence"]["width"], doc["sequence"]["height"])
    filename = "assets/generated/" + key + ".mp4"
    output = tmp / "clip.mp4"
    cut = dict(id=key, kind="video", hasAudio=False)
    if action == "import":
        name = Path(text(data["filename"], 255))
        ext = name.suffix.lower()
        require(ext in media.MEDIA | media.IMAGES, "Unsupported media type.")
        raw = tmp / ("input" + ext)
        with raw.open("xb") as dest:
            shutil.copyfileobj(stream, dest)
        cut["label"] = text(name.stem, 255)
        original = f"assets/imported/{key}{ext}"
        if ext in media.IMAGES:
            with Image.open(raw) as image:
                media.still(ImageOps.exif_transpose(image), media.FPS*4, size, output)
            cut.update(frames=media.FPS*4, original=original)
        else:
            cut.update(media.inspect(raw))
            if ext in {".webm", ".mkv", ".ogg", ".flac", ".opus", ".aac"}:
                if cut["kind"] == "audio":
                    filename, output = filename[:-4] + ".wav", tmp / "clip.wav"
                    media.run(media.source(raw) + ["-vn", "-ar", "48000", str(output)])
                else:
                    media.run(media.source(raw) + ["-vf", f"{media.FPS_FILTER},pad=ceil(iw/2)*2:ceil(ih/2)*2",
                              "-pix_fmt", "yuv420p", "-c:v", "libx264", "-crf", "16",
                              "-c:a", "aac", "-ar", "48000", str(output)])
                cut.update(original=original, **media.inspect(output))
            else:
                output, filename = raw, original
    elif action == "title":
        value = text(data["text"], 280)
        frames = number(data["frames"], 1, 60*media.FPS, "Title length in frames")
        media.still(media.title_card(value, size), frames, size, output)
        cut.update(label=" ".join(value.split())[:60], frames=frames, text=value)
    else:
        row = find(doc, data["id"])[2]
        src = asset(doc, row["cut"])
        if src.get("kind") == "audio":
            filename, output = filename[:-4] + ".m4a", tmp / "clip.m4a"
        media.render(base, doc, output, solo=row)
        cut.update(label=text(data["label"]), frames=row["outFrame"]-row["inFrame"],
                   hasAudio=src.get("hasAudio", False), kind=src.get("kind", "video"))
    cut["file"] = filename
    files = [(output, local(base, filename))]
    if cut.get("hasAudio"):
        wave = tmp / "wave.png"
        wave.write_bytes(media.waveform(output))
        cut["waveform"] = f"assets/generated/{key}.png"
        files.append((wave, local(base, cut["waveform"])))
    if "original" in cut:
        files.append((raw, local(base, original)))
    return cut, files


def edit(name, rev, actor, action, data, stream=None):
    base = folder(name)
    doc = load(name)
    check(doc, rev)
    selected, files = None, []
    with tempfile.TemporaryDirectory(dir=base) as tmp:
        if action in ("import", "title", "clip"):
            cut, files = make_asset(base, doc, action, data, stream, Path(tmp))
            doc["cuts"].append(cut)
            summary = "Saved to library: " + cut["label"]
        elif action == "restore":
            prior = number(data["revision"], 0, rev-1, "Restore revision")
            doc = load(name, prior)
            summary = f"Restored revision {prior}"
        else:
            summary, selected = change(doc, action, data)
        # Recheck after slow media work. The app and CLI hold this lock only for publication.
        with local(base, ".edit.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            current = load(name)
            check(current, rev)
            doc.update(revision=rev+1, lastEdit=dict(actor=actor, summary=summary,
                       time=datetime.now(timezone.utc).isoformat(), clip=selected))
            saved = False
            try:
                for src, dst in files:
                    os.link(src, dst)
                validate(base, doc)
                local(base, ".history").mkdir(exist_ok=True, mode=0o700)
                atomic(local(base, f".history/{rev}.json"), encode(current))
                atomic(base / "project.v2", encode(doc))
                saved = True
            finally:
                # An interrupt just after replacement must not remove the new revision's assets.
                if not saved and files and load(name)["revision"] == rev:
                    for src, dst in files:
                        if dst.exists() and dst.samefile(src):
                            dst.unlink()
    return doc


def export(name, rev):
    doc = load(name)
    check(doc, rev)
    base = folder(name)
    relative = f"{FINAL_EDITS}/edit-r{rev}-{uuid4().hex[:8]}.mp4"
    dest = local(base, relative)
    dest.parent.mkdir(mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=base) as tmp:
        output = Path(tmp) / "export.mp4"
        media.render(base, doc, output)
        os.link(output, dest)
    return relative
