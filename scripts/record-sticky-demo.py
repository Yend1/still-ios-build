"""Collect real XCTest screen recordings and crop the swipe/reopen transactions."""
import json
from pathlib import Path
import shutil
import subprocess
import sys


def export_movie(raw, output, crop, capture_start, events, orientation, paper=None):
    if len(crop) != 4 or len(events) != 3:
        raise ValueError("Invalid recording cues")
    x, y, w, h = crop
    if not (0 <= x < 1 and 0 <= y < 1 and w > 0 and h > 0 and x + w <= 1.002 and y + h <= 1.002):
        raise ValueError(f"Invalid cover bounds: {crop}")
    swipe_at, tap_at, settled_at = events
    if not (capture_start < swipe_at < tap_at <= settled_at):
        raise ValueError(f"Invalid gesture timestamps: {events}")
    settled = float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                                             "-of", "default=nw=1:nk=1", str(raw)]))
    crop_filter = f"crop=w='trunc(iw*{w:.8f}/2)*2':h='trunc(ih*{h:.8f}/2)*2':x='iw*{x:.8f}':y='ih*{y:.8f}'"
    pink, reopened = note_switch_times(raw, crop_filter)
    # Some VFR recordings hold their final frame longer than wall time. Verify
    # the actual display changes and keep both transitions inside the excerpt.
    start = max(0, pink - 2.5)
    filters = ["fps=30:eof_action=pass", "tpad=stop_mode=clone:stop_duration=1",
               f"trim=start={start:.3f}", "setpts=PTS-STARTPTS"]
    # XCTest may finish the recording almost immediately after the returned
    # paper appears. Hold that last genuine frame long enough to read the note.
    length = max(min(settled, reopened + 1.55), reopened + 1.15) - start
    # XCUITest may wait for accessibility to settle between gestures. Omit only
    # that stationary interval while preserving the recorded motion at full speed.
    if length > 10:
        before_cut = pink - start + 0.9
        after_cut = max(before_cut, min(reopened - start - 1.0, before_cut + length - 9.4))
        if after_cut > before_cut:
            filters.extend([f"select='not(between(t,{before_cut:.3f},{after_cut:.3f}))'", "setpts=N/(30*TB)"])
            length -= after_cut - before_cut
    width, height = (900, 1280) if orientation == "portrait" else (1280, 900)
    filters.extend([crop_filter,
                    f"scale={width}:{height}", "setsar=1", "tpad=stop_mode=clone:stop_duration=3", "format=yuv420p"])
    output.parent.mkdir(parents=True, exist_ok=True)
    duration = min(10, max(5, length))
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", str(raw), "-an", "-vf", ",".join(filters),
                    "-t", f"{duration:.3f}", "-c:v", "libx264", "-preset", "fast", "-crf", "18", "-movflags", "+faststart",
                    str(output)], check=True)
    info = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                              "stream=width,height:format=duration", "-of", "json", str(output)]))
    track = info["streams"][0]
    if (track["width"], track["height"]) != (width, height) or not 4.9 <= float(info["format"]["duration"]) <= 10.1:
        raise RuntimeError(f"Unexpected demo format: {info}")
    first_pink, _ = note_switch_times(output)
    if paper:
        tear = verify_downward_tear(output, paper, first_pink)
        still = output.with_name(output.stem + "-tearing.png")
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-ss", f"{tear:.4f}", "-i", str(output),
                        "-frames:v", "1", str(still)], check=True)
    print(f"Saved {output.name}: {info}", flush=True)


def note_switch_times(movie, crop=None):
    filter_chain = (crop + "," if crop else "") + "fps=8:eof_action=pass,tpad=stop_mode=clone:stop_duration=1,scale=32:40"
    frames = subprocess.check_output(["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(movie), "-vf",
                                      filter_chain, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
    # Both covers place these samples inside the writing card. The fixture starts
    # yellow, files it to reveal fresh pink paper, then reopens the yellow note.
    frame_size = 32 * 40 * 3
    colors = []
    for start in range(0, len(frames) - frame_size + 1, frame_size):
        yellow = pink = 0
        for row in range(8, 18):
            for col in range(7, 16):
                i = start + (row * 32 + col) * 3
                r, g, b = frames[i:i + 3]
                yellow += r >= g - 5 and g > 135 and g - b > 32
                pink += r - g > 34 and r - b > 18
        color = "yellow" if yellow > 40 else "pink" if pink > 40 else None
        if color:
            frame = start // frame_size
            if colors and colors[-1][0] == color and frame - colors[-1][2] <= 2:
                colors[-1][2] = frame
            else:
                colors.append([color, frame, frame])
    lasting = [row for row in colors if row[2] - row[1] >= 2]
    # A whole XCUI recording can begin with the previous test or Springboard.
    # The last stable file-and-reopen sequence belongs to the measured transaction.
    for i in reversed(range(2, len(lasting))):
        if [row[0] for row in lasting[i - 2:i + 1]] == ["yellow", "pink", "yellow"]:
            return lasting[i - 1][1] / 8, lasting[i][1] / 8
    raise RuntimeError("The movie does not show a settled yellow/pink/yellow note change")


def verify_downward_tear(movie, paper, first_pink):
    """Look for new pink above the descending original, with tape still fixed to the desk."""
    x, y, w, h = paper
    width, height, rate = 180, 240, 24
    end = first_pink + 0.55
    frames = subprocess.check_output(["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(movie),
                                      "-t", f"{end:.3f}", "-vf", f"fps={rate},scale={width}:{height}",
                                      "-pix_fmt", "rgb24", "-f", "rawvideo", "-"])
    stride = width * height * 3
    def region(x0, x1, y0, y1):
        left, right = max(0, round((x + w * x0) * width)), min(width, round((x + w * x1) * width))
        top, bottom = max(0, round((y + h * y0) * height)), min(height, round((y + h * y1) * height))
        return [(row * width + col) * 3 for row in range(top, max(top + 1, bottom)) for col in range(left, right)]
    upper = region(0.20, 0.80, 0.08, 0.19)
    lower = region(0.20, 0.80, 0.62, 0.82)
    # The exposed portion of tape above the paper sits against the desk, so its
    # color should be stable even when the paper underneath changes.
    tape = region(0.40, 0.55, -0.023, -0.006)
    matches = []
    for frame in range(len(frames) // stride):
        start = frame * stride
        pink = sum(1 for i in upper if frames[start + i] - frames[start + i + 1] > 34 and
                   frames[start + i] - frames[start + i + 2] > 18)
        yellow = sum(1 for i in lower if frames[start + i + 1] > 135 and
                     frames[start + i + 1] - frames[start + i + 2] > 32)
        change = sum(abs(frames[start + i + channel] - frames[i + channel])
                     for i in tape for channel in range(3)) / (3 * len(tape))
        if pink > len(upper) * 0.65 and yellow > len(lower) * 0.65 and change < 10:
            matches.append(frame)
    if not any(b == a + 1 for a, b in zip(matches, matches[1:])):
        raise RuntimeError(f"{movie.name} does not visibly tear down from stationary tape")
    return matches[len(matches) // 2] / rate


def collect_sources(attachments, destination):
    manifest = json.loads((attachments / "manifest.json").read_text())
    destination.mkdir(parents=True, exist_ok=True)
    incomplete = []
    for orientation in ("portrait", "landscape"):
        test = f"ClosedStickyShelfJourneyTests/testRecord{orientation.title()}NoteChange()"
        entries = next((row["attachments"] for row in manifest if row["testIdentifier"] == test), [])
        recording = next((row for row in entries if row["suggestedHumanReadableName"].startswith("Screen Recording")), None)
        timing = next((row for row in entries if row["suggestedHumanReadableName"].startswith("Sticky motion timing")), None)
        if not recording or not timing:
            incomplete.append(orientation)
            continue
        data = json.loads((attachments / timing["exportedFileName"]).read_text())
        base = destination / f"Closed-sticky-notes-{orientation}-source.mp4"
        shutil.copyfile(attachments / recording["exportedFileName"], base)
        data.update(orientation=orientation, captureStart=recording["timestamp"])
        base.with_suffix(".json").write_text(json.dumps(data))
        print(f"Saved {orientation} native screen recording and measured timing", flush=True)
    if incomplete:
        raise RuntimeError(f"No complete native gesture evidence for {', '.join(incomplete)}")


def render_sources(folder, destination):
    for orientation in ("portrait", "landscape"):
        raw = folder / f"Closed-sticky-notes-{orientation}-source.mp4"
        cue = json.loads(raw.with_suffix(".json").read_text())
        export_movie(raw, destination / f"Closed-sticky-notes-{orientation}.mp4", cue["crop"],
                     cue["captureStart"], cue["events"], orientation, cue.get("paper"))


if __name__ == "__main__":
    mode, source, target = sys.argv[1:]
    action = {"collect": collect_sources, "render": render_sources}[mode]
    action(Path(source), Path(target))
