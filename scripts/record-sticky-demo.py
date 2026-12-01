"""Record only the actual XCUITest swipe/reopen gesture on the selected simulator."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time


def export_movie(raw, output, crop, capture_start, events, orientation):
    if len(crop) != 4 or len(events) != 3:
        raise ValueError("Invalid recording cues")
    x, y, w, h = crop
    if not (0 <= x < 1 and 0 <= y < 1 and w > 0 and h > 0 and x + w <= 1.002 and y + h <= 1.002):
        raise ValueError(f"Invalid cover bounds: {crop}")
    swipe_at, tap_at, settled_at = events
    if not (capture_start < swipe_at < tap_at <= settled_at):
        raise ValueError(f"Invalid gesture timestamps: {events}")
    # SIGINT immediately follows the test's settled marker. Align to the actual
    # stream end so encoder startup latency cannot clip the beginning of the swipe.
    settled = float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                                             "-of", "default=nw=1:nk=1", str(raw)]))
    swipe = max(0, settled - (settled_at - swipe_at))
    crop_filter = f"crop=w='trunc(iw*{w:.8f}/2)*2':h='trunc(ih*{h:.8f}/2)*2':x='iw*{x:.8f}':y='ih*{y:.8f}'"
    pink, reopened = note_switch_times(raw, crop_filter)
    # Some VFR recordings hold their final frame longer than wall time. Verify
    # the actual display changes and keep both transitions inside the excerpt.
    start = max(0, pink - 3.5, min(swipe - 0.65, pink - 1.6))
    filters = ["fps=30", f"trim=start={start:.3f}", "setpts=PTS-STARTPTS"]
    length = min(settled, reopened + 1.45) - start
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
    note_switch_times(output)
    print(f"Saved {output.name}: {info}", flush=True)


def note_switch_times(movie, crop=None):
    filter_chain = (crop + "," if crop else "") + "fps=8,scale=32:40"
    frames = subprocess.check_output(["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(movie), "-vf",
                                      filter_chain, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
    # Both covers place these samples inside the writing card. The fixture starts
    # yellow, files it to reveal fresh pink paper, then reopens the yellow note.
    phase = 0
    transitions = []
    frame_size = 32 * 40 * 3
    for start in range(0, len(frames) - frame_size + 1, frame_size):
        yellow = pink = 0
        for row in range(8, 18):
            for col in range(7, 16):
                i = start + (row * 32 + col) * 3
                r, g, b = frames[i:i + 3]
                yellow += r >= g - 5 and g > 135 and g - b > 32
                pink += r - g > 34 and r - b > 18
        if (phase == 0 and yellow > 40) or (phase == 1 and pink > 40) or (phase == 2 and yellow > 40):
            transitions.append(start / frame_size / 8)
            phase += 1
    if phase != 3:
        raise RuntimeError(f"The encoded movie does not show the whole yellow/pink/yellow note change (phase {phase})")
    return transitions[1], transitions[2]


def record(device, work):
    started = time.time()
    listed = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "-j"]))["devices"]
    simulator = next((row for entries in listed.values() for row in entries if row["udid"] == device), {})
    default = Path.home() / "Library/Developer/CoreSimulator/Devices" / device / "data"
    data = Path(simulator.get("dataPath", default)) / "Containers/Data/Application"
    done = work / "sticky-tests-finished"
    saved = set()
    seen = set()
    while len(saved) < 2:
        for cue in data.glob("*/Documents/still-sticky-demo-*.start"):
            if cue in seen or cue.stat().st_mtime < started - 2:
                continue
            seen.add(cue)
            orientation = cue.name.split("-")[3]
            if orientation not in ("portrait", "landscape") or orientation in saved:
                continue
            try:
                capture(device, work, cue, done, orientation)
                saved.add(orientation)
            except (RuntimeError, subprocess.CalledProcessError, ValueError) as error:
                print(f"{orientation} capture failed: {error}", flush=True)
                raw = work / f"sticky-{orientation}-raw.mp4"
                if raw.is_file() and raw.stat().st_size > 4096:
                    diagnostics = work / "sticky-demo" / "diagnostics"
                    diagnostics.mkdir(parents=True, exist_ok=True)
                    raw.replace(diagnostics / f"{orientation}-incomplete.mp4")
                    (diagnostics / f"{orientation}-error.txt").write_text(str(error))
        if done.exists() and len(saved) < 2:
            raise RuntimeError(f"The simulator tests finished. Available recordings: {sorted(saved)}")
        time.sleep(0.15)


def capture(device, work, cue, done, orientation):
    raw = work / f"sticky-{orientation}-raw.mp4"
    print(f"Recording the {orientation} cover for {device}", flush=True)
    capture_start = time.time()
    log = work / f"sticky-{orientation}-recorder.log"
    with log.open("w") as recorder_log:
        proc = subprocess.Popen(["xcrun", "simctl", "io", device, "recordVideo", "--codec=h264", "--force", str(raw)],
                                stdout=recorder_log, stderr=subprocess.STDOUT)
    stop = cue.with_suffix(".stop")
    try:
        while time.time() - capture_start < 3.5 and proc.poll() is None:
            if "recording started" in log.read_text(errors="replace").lower():
                break
            time.sleep(0.1)
        if proc.poll() is not None:
            raise RuntimeError(f"Simulator recording exited early: {proc.returncode}, {log.read_text(errors='replace')}")
        cue.with_suffix(".ready").touch()
        while not stop.exists():
            if proc.poll() is not None or time.time() - capture_start > 40 or done.exists():
                raise RuntimeError("The simulator did not finish its recorded swipe and reopen")
            time.sleep(0.1)
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGINT)
            try:
                proc.wait(timeout=15)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
    source = work / "sticky-demo" / f"Closed-sticky-notes-{orientation}-source.mp4"
    source.parent.mkdir(parents=True, exist_ok=True)
    if not raw.is_file() or raw.stat().st_size < 4096:
        raise RuntimeError("The simulator did not write a movie")
    raw.replace(source)
    source.with_suffix(".json").write_text(json.dumps({"orientation": orientation, "crop": json.loads(cue.read_text()),
                                                      "captureStart": capture_start, "events": json.loads(stop.read_text())}))
    print(f"Saved {source.name} and its measured viewport and interaction times", flush=True)


def render_sources(folder, destination):
    for orientation in ("portrait", "landscape"):
        raw = folder / f"Closed-sticky-notes-{orientation}-source.mp4"
        cue = json.loads(raw.with_suffix(".json").read_text())
        export_movie(raw, destination / f"Closed-sticky-notes-{orientation}.mp4", cue["crop"],
                     cue["captureStart"], cue["events"], orientation)


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "render":
        render_sources(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        record(sys.argv[1], Path(os.environ["RUNNER_TEMP"]))
