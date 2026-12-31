import io
import math
import re
import subprocess

import imageio_ffmpeg
from PIL import Image, ImageDraw, ImageFont

FF = [imageio_ffmpeg.get_ffmpeg_exe(), "-nostdin", "-hide_banner", "-nostats", "-n"]
FPS = 30
# Match audio_range's time origin even when the first picture arrives after the sound.
FPS_FILTER = f"fps={FPS}:start_time=0"
SAMPLES = 48000 // FPS
IMAGES = {".jpg", ".jpeg", ".png", ".webp"}
MEDIA = {".mp4", ".m4v", ".mov", ".mkv", ".webm", ".wav", ".mp3", ".m4a",
         ".aac", ".flac", ".ogg", ".aif", ".aiff", ".opus"}
FORMATS = "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,wav,mp3,aac,flac,ogg,aiff"


def source(path):
    return ["-protocol_whitelist", "file", "-format_whitelist", FORMATS, "-i", str(path)]


def run(args, data=None, info=False):
    result = subprocess.run(FF + ["-v", "info" if info else "error"] + args,
                            input=data, capture_output=True)
    log = result.stderr.decode(errors="replace")
    if result.returncode:
        raise ValueError("FFmpeg: " + log.strip()[-600:])
    return result.stdout, log


def inspect(path):
    # Count frames after the same 30 fps conversion used for trimming variable-rate footage.
    progress, log = run(["-xerror"] + source(path) + [
        "-map", "0:V:0?", "-map", "0:a:0?", "-vf", FPS_FILTER, "-ar", "48000",
        "-ac", "2", "-progress", "pipe:1", "-f", "null", "-"], info=True)
    stats = dict(line.split("=", 1) for line in progress.decode().splitlines() if "=" in line)
    video = "frame" in stats
    audio = re.search(r"Stream #0:\d+.*: Audio:[^\n]*", log.split("Stream mapping:")[0])
    frames = int(stats["frame"]) if video else math.ceil(int(stats["out_time_us"]) * FPS / 1e6)
    if frames < 1 or not (video or audio):
        raise ValueError("No playable video or audio in this file.")
    return dict(kind="video" if video else "audio", frames=frames, hasAudio=bool(audio),
                mono=bool(audio and ", mono," in audio.group()))


def waveform(path):
    return run(source(path) + ["-filter_complex",
               "[0:a:0]aresample=8000,aformat=channel_layouts=mono,showwavespic=s=1200x60:colors=white:scale=sqrt",
               "-frames:v", "1", "-c:v", "png", "-f", "image2pipe", "-"])[0]


def title_card(text, size):
    w, h = size
    image = Image.new("RGB", size, (245, 242, 235))
    draw = ImageDraw.Draw(image)
    for px in range(round(min(w, h) * .14), 15, -2):
        font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", px)
        lines = []
        for paragraph in text.splitlines():
            line = ""
            for word in paragraph.split():
                candidate = (line + " " + word).strip()
                if line and draw.textlength(candidate, font) > w * .82:
                    lines.append(line)
                    line = word
                else:
                    line = candidate
            lines.append(line)
        card = "\n".join(lines)
        style = dict(font=font, spacing=px // 8, align="center")
        x, y, right, bottom = draw.multiline_textbbox((0, 0), card, **style)
        if right - x <= w * .86 and bottom - y <= h * .8:
            draw.multiline_text(((w - right - x) / 2, (h - bottom - y) / 2), card,
                                fill=(26, 26, 26), **style)
            return image
    raise ValueError("The title won't fit. Use fewer words or shorter lines.")


def still(image, frames, size, dest):
    image.thumbnail(size)
    buffer = io.BytesIO()
    image.convert("RGB").save(buffer, format="PNG")
    w, h = size
    run(["-framerate", str(FPS), "-f", "image2pipe", "-i", "pipe:0", "-vf",
         f"pad={w}:{h}:(ow-iw)/2:(oh-ih)/2,loop=loop=-1:size=1:start=0",
         "-frames:v", str(frames), "-c:v", "libx264", "-pix_fmt", "yuv420p",
         "-movflags", "+faststart", str(dest)], buffer.getvalue())


def audio_range(start, stop, mono):
    # FFmpeg's default center-channel matrix lowers a mono recording by 3 dB.
    channels = "pan=stereo|c0=c0|c1=c0" if mono else "aformat=channel_layouts=stereo"
    return (f"aresample=48000:async=1:first_pts=0,{channels},"
            f"atrim=start_sample={start*SAMPLES}:end_sample={stop*SAMPLES},asetpts=PTS-STARTPTS")


def render(folder, project, dest, solo=None):
    seq = project["sequence"]
    video, sound = seq["clips"], seq["audio"]
    cuts = {c["id"]: c for c in project["cuts"]}
    if solo:
        item = dict(solo, startFrame=0)
        audio_only = cuts[item["cut"]].get("kind") == "audio"
        video, sound = ([], [item]) if audio_only else ([item], [])
    if not video and not solo:
        raise ValueError("Add a video clip before exporting the sequence.")
    total = sum(c["outFrame"] - c["inFrame"] for c in video or sound)
    w, h = seq["width"], seq["height"]
    args = ["-filter_complex_threads", "3"]
    filters = [f"anullsrc=r=48000:cl=stereo,atrim=end_sample={total*SAMPLES}[bed]"]
    stems = ["[bed]"]
    pictures = []
    for i, clip in enumerate(video + sound):
        cut = cuts[clip["cut"]]
        start, end, at = clip["inFrame"], clip["outFrame"], clip["startFrame"]
        args += ["-threads", "2"] + source(folder / cut["file"])
        if i < len(video):
            filters.append(f"[{i}:V:0]{FPS_FILTER},trim=start_frame={start}:end_frame={end},"
                           f"setpts=PTS-STARTPTS,scale={w}:{h}:force_original_aspect_ratio=decrease:"
                           f"force_divisible_by=2,pad={w}:{h}:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p[v{i}]")
            pictures.append(f"[v{i}]")
        if at < total and cut.get("hasAudio") and not clip.get("muted") and clip.get("volume", 1) > 0:
            stop = min(end, start + total - at)
            filters.append(f"[{i}:a:0]{audio_range(start,stop,cut.get('mono'))},volume={clip.get('volume',1)},"
                           f"adelay={at*SAMPLES}S:all=1[a{i}]")
            stems.append(f"[a{i}]")
    filters.append("".join(stems) + f"amix=inputs={len(stems)}:duration=first:normalize=0,"
                   "alimiter=limit=0.96:level=0:latency=1[mix]")
    if pictures:
        filters.append("".join(pictures) + f"concat=n={len(pictures)}:v=1:a=0[video]")
    args += ["-filter_complex", ";".join(filters)]
    if pictures:
        args += ["-map", "[video]", "-c:v", "libx264", "-threads", "4", "-r", str(FPS),
                 "-preset", "fast", "-crf", "18",
                 "-movflags", "+faststart"]
    args += ["-map", "[mix]", "-c:a", "aac", "-b:a", "192k", "-ar", "48000"]
    run(args + [str(dest)])
