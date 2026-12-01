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
    swipe, tap, settled = (t - capture_start for t in events)
    if not (0 < swipe < tap <= settled):
        raise ValueError(f"Invalid gesture timestamps: {events}")
    start = max(0, swipe - 0.65)
    filters = ["fps=30", f"trim=start={start:.3f}", "setpts=PTS-STARTPTS"]
    length = settled - start
    # XCUITest may wait for accessibility to settle between gestures. Omit only
    # that stationary interval while preserving the recorded motion at full speed.
    if length > 10:
        before_cut = min(4.0, max(0, tap - start - 1.0))
        after_cut = max(before_cut, min(tap - start - 0.35, before_cut + length - 9.4))
        if after_cut > before_cut:
            filters.extend([f"select='not(between(t,{before_cut:.3f},{after_cut:.3f}))'", "setpts=N/(30*TB)"])
            length -= after_cut - before_cut
    width, height = (900, 1280) if orientation == "portrait" else (1280, 900)
    filters.extend([f"crop=w='trunc(iw*{w:.8f}/2)*2':h='trunc(ih*{h:.8f}/2)*2':x='iw*{x:.8f}':y='ih*{y:.8f}'",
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
    print(f"Saved {output.name}: {info}", flush=True)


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
    export_movie(raw, work / f"sticky-demo/Closed-sticky-notes-{orientation}.mp4", json.loads(cue.read_text()),
                 capture_start, json.loads(stop.read_text()), orientation)


if __name__ == "__main__":
    record(sys.argv[1], Path(os.environ["RUNNER_TEMP"]))
