"""
Shared Flutter ARA Assessment Visual & Native E2E Dual Video Recorder
(.mp4 + .webm) and Checkpoint Extractor (`ara_desktop`).

Supports:
1. `encode-frames`: Reads a `manifest.json` + PNG frames captured by
   `AraVisualE2eRecorder` (`test/helpers/ara_visual_e2e_recorder.dart`) or
   `integration_test`, encodes universally playable H.264 `.mp4`
   (`libx264`, `yuv420p`, `-movflags +faststart`) AND `.webm`, preserves key
   checkpoint PNGs for multimodal Vision QA (`read_file`), and verifies output
   streams via `ffprobe`.
2. `record-window`: Captures a live visible Windows Flutter window (default
   title `ARA Assessment`, discovered dynamically via Win32 `EnumWindows` or
   fallback desktop capture) using `ffmpeg -f gdigrab` while running an E2E
   command, finalizes H.264 `.mp4` + `.webm`, extracts keyframes, and verifies
   stream integrity via `ffprobe`.
3. `probe`: Prints ffprobe stream metadata as JSON.
"""

from __future__ import annotations

import argparse
import ctypes
import glob
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple


def find_ffmpeg_executable() -> Optional[str]:
    """Locate ffmpeg on PATH or inside portable local caches."""
    on_path = shutil.which("ffmpeg")
    if on_path:
        return on_path

    local_app_data = os.environ.get("LOCALAPPDATA") or str(
        Path.home() / "AppData" / "Local"
    )
    candidates = sorted(
        glob.glob(
            os.path.join(local_app_data, "Microsoft", "WinGet", "Links", "ffmpeg*.exe")
        )
        + glob.glob(
            os.path.join(local_app_data, "ms-playwright", "ffmpeg-*", "ffmpeg*.exe")
        ),
        reverse=True,
    )
    for cand in candidates:
        if os.path.isfile(cand):
            return cand
    return None


def find_ffprobe_executable() -> Optional[str]:
    on_path = shutil.which("ffprobe")
    if on_path:
        return on_path
    ffmpeg_path = find_ffmpeg_executable()
    if ffmpeg_path:
        sibling = Path(ffmpeg_path).with_name(
            "ffprobe.exe" if os.name == "nt" else "ffprobe"
        )
        if sibling.is_file():
            return str(sibling)
    return None


def probe_video_metadata(video_path: Path | str) -> Dict[str, object]:
    """Inspect .mp4/.webm stream metadata via ffprobe."""
    dst = Path(video_path)
    fallback_size = dst.stat().st_size if dst.is_file() else 0
    ffprobe_exe = find_ffprobe_executable()
    if not ffprobe_exe or not dst.is_file():
        return {"size_bytes": fallback_size}
    cmd = [
        ffprobe_exe,
        "-v",
        "error",
        "-select_streams",
        "v:0",
        "-show_entries",
        "stream=codec_name,pix_fmt,width,height,nb_frames:format=duration,size",
        "-of",
        "json",
        str(dst),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        return {"size_bytes": fallback_size, "probe_error": proc.stderr.strip()}
    try:
        parsed = json.loads(proc.stdout or "{}")
    except json.JSONDecodeError as exc:
        return {"size_bytes": fallback_size, "probe_error": str(exc)}
    stream = (parsed.get("streams") or [{}])[0]
    fmt = parsed.get("format") or {}
    try:
        duration_s = round(float(fmt.get("duration") or 0.0), 2)
    except (TypeError, ValueError):
        duration_s = 0.0
    try:
        size_bytes = int(fmt.get("size") or fallback_size)
    except (TypeError, ValueError):
        size_bytes = fallback_size
    return {
        "codec": stream.get("codec_name"),
        "pix_fmt": stream.get("pix_fmt"),
        "width": stream.get("width"),
        "height": stream.get("height"),
        "nb_frames": stream.get("nb_frames"),
        "duration_s": duration_s,
        "size_bytes": size_bytes,
    }


def _run_ffmpeg_encode(
    ffmpeg_exe: str,
    input_args: List[str],
    output_path: Path,
    codec_profiles: List[List[str]],
    *,
    vf: str = "pad=ceil(iw/2)*2:ceil(ih/2)*2",
    extra_out_args: Optional[List[str]] = None,
) -> Path:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_dst = output_path.with_suffix(f".tmp{output_path.suffix}")
    if tmp_dst.exists():
        tmp_dst.unlink()

    last_err = ""
    for v_args in codec_profiles:
        cmd = [
            ffmpeg_exe,
            "-y",
            "-hide_banner",
            "-loglevel",
            "error",
            *input_args,
            "-vf",
            vf,
            *v_args,
            *(extra_out_args or []),
            "-an",
            str(tmp_dst),
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True)
        if proc.returncode == 0 and tmp_dst.is_file() and tmp_dst.stat().st_size > 0:
            if output_path.exists():
                output_path.unlink()
            os.replace(tmp_dst, output_path)
            return output_path
        last_err = proc.stderr or proc.stdout or f"exit={proc.returncode}"
        if tmp_dst.exists():
            tmp_dst.unlink()

    raise RuntimeError(f"ffmpeg failed encoding {output_path}: {last_err}")


def encode_mp4_from_input(
    ffmpeg_exe: str,
    input_args: List[str],
    mp4_path: Path,
    *,
    extra_out_args: Optional[List[str]] = None,
) -> Path:
    return _run_ffmpeg_encode(
        ffmpeg_exe,
        input_args,
        mp4_path,
        [
            [
                "-c:v",
                "libx264",
                "-pix_fmt",
                "yuv420p",
                "-preset",
                "fast",
                "-crf",
                "20",
                "-movflags",
                "+faststart",
            ],
            ["-c:v", "mpeg4", "-q:v", "4", "-movflags", "+faststart"],
        ],
        extra_out_args=extra_out_args,
    )


def encode_webm_from_mp4(ffmpeg_exe: str, mp4_path: Path, webm_path: Path) -> Path:
    return _run_ffmpeg_encode(
        ffmpeg_exe,
        ["-i", str(mp4_path)],
        webm_path,
        [
            [
                "-c:v",
                "libvpx",
                "-pix_fmt",
                "yuv420p",
                "-threads",
                "8",
                "-deadline",
                "realtime",
                "-cpu-used",
                "8",
                "-crf",
                "28",
                "-b:v",
                "800k",
            ],
            [
                "-c:v",
                "libvpx-vp9",
                "-pix_fmt",
                "yuv420p",
                "-threads",
                "8",
                "-row-mt",
                "1",
                "-crf",
                "34",
                "-b:v",
                "0",
                "-deadline",
                "realtime",
                "-cpu-used",
                "8",
            ],
        ],
    )


def extract_keyframes(
    ffmpeg_exe: str,
    mp4_path: Path,
    out_dir: Path,
    *,
    count: int = 4,
) -> List[str]:
    """Extract evenly spaced PNG keyframes from an MP4 for multimodal Vision QA."""
    out_dir.mkdir(parents=True, exist_ok=True)
    meta = probe_video_metadata(mp4_path)
    duration = float(meta.get("duration_s") or 0.0)
    saved: List[str] = []
    if duration <= 0.0:
        timestamps = [0.0]
    else:
        fractions = [i / max(1, count - 1) for i in range(count)]
        timestamps = [
            round(max(0.0, min(duration - 0.05, duration * f)), 2) for f in fractions
        ]

    for idx, ts in enumerate(timestamps, start=1):
        png_path = out_dir / f"keyframe_{idx:02d}_{ts:.2f}s.png"
        cmd = [
            ffmpeg_exe,
            "-y",
            "-hide_banner",
            "-loglevel",
            "error",
            "-ss",
            str(ts),
            "-i",
            str(mp4_path),
            "-frames:v",
            "1",
            str(png_path),
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True)
        if proc.returncode == 0 and png_path.is_file() and png_path.stat().st_size > 0:
            saved.append(str(png_path))
    return saved


def encode_frames_manifest(
    frames_dir: Path,
    output_base: Path,
    *,
    also_webm: bool = True,
) -> Dict[str, object]:
    """Encode PNG frame sequence + manifest.json into H.264 .mp4 and optional .webm."""
    ffmpeg_exe = find_ffmpeg_executable()
    if not ffmpeg_exe:
        raise RuntimeError("ffmpeg executable not found on PATH.")

    manifest_path = frames_dir / "manifest.json"
    if not manifest_path.is_file():
        raise FileNotFoundError(f"Frame manifest not found: {manifest_path}")

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    fps = int(manifest.get("fps") or 12)
    frames = manifest.get("frames") or []
    if not frames:
        raise RuntimeError(f"Manifest contains 0 frames: {manifest_path}")

    concat_path = frames_dir / "concat.txt"
    lines: List[str] = []
    last_frame_path: Optional[Path] = None
    for entry in frames:
        rel_file = entry["file"]
        hold_frames = max(1, int(entry.get("hold_frames") or 1))
        frame_path = (frames_dir / rel_file).resolve()
        if not frame_path.is_file():
            continue
        escaped = str(frame_path).replace("\\", "/").replace("'", "'\\''")
        duration_sec = hold_frames / float(fps)
        lines.append(f"file '{escaped}'")
        lines.append(f"duration {duration_sec:.4f}")
        last_frame_path = frame_path

    if not lines or last_frame_path is None:
        raise RuntimeError(f"No readable frame PNG files found in {frames_dir}")

    escaped_last = str(last_frame_path).replace("\\", "/").replace("'", "'\\''")
    lines.append(f"file '{escaped_last}'")
    concat_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    mp4_path = output_base.with_suffix(".mp4")
    encode_mp4_from_input(
        ffmpeg_exe,
        ["-f", "concat", "-safe", "0", "-i", str(concat_path)],
        mp4_path,
        extra_out_args=["-r", str(fps)],
    )
    mp4_meta = probe_video_metadata(mp4_path)

    webm_path: Optional[Path] = None
    if also_webm:
        webm_path = output_base.with_suffix(".webm")
        encode_webm_from_mp4(ffmpeg_exe, mp4_path, webm_path)

    checkpoints_dst = output_base.parent / f"{output_base.stem}_checkpoints"
    checkpoints_dst.mkdir(parents=True, exist_ok=True)
    saved_checkpoints: List[str] = []
    checkpoints_src = frames_dir / "checkpoints"
    if checkpoints_src.is_dir():
        for png in sorted(checkpoints_src.glob("*.png")):
            target = checkpoints_dst / png.name
            shutil.copy2(png, target)
            saved_checkpoints.append(str(target))
    if not saved_checkpoints:
        saved_checkpoints = extract_keyframes(ffmpeg_exe, mp4_path, checkpoints_dst)

    return {
        "mode": "encode-frames",
        "mp4": str(mp4_path),
        "webm": str(webm_path) if webm_path else None,
        "metadata": mp4_meta,
        "frame_count": len(frames),
        "fps": fps,
        "checkpoints": saved_checkpoints,
    }


def _find_windows_hwnd_and_rect(
    title_substring: str,
) -> Optional[Tuple[int, str, Tuple[int, int, int, int]]]:
    """Find a visible Win32 top-level window matching `title_substring`."""
    if os.name != "nt":
        return None
    user32 = ctypes.windll.user32
    try:
        user32.SetProcessDPIAware()
    except Exception:
        pass

    matches: List[Tuple[int, str, Tuple[int, int, int, int]]] = []
    EnumWindowsProc = ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)

    class RECT(ctypes.Structure):
        _fields_ = [
            ("left", ctypes.c_long),
            ("top", ctypes.c_long),
            ("right", ctypes.c_long),
            ("bottom", ctypes.c_long),
        ]

    needle = title_substring.lower()

    def _callback(hwnd, _lparam):
        if not user32.IsWindowVisible(hwnd):
            return True
        length = user32.GetWindowTextLengthW(hwnd)
        if length <= 0:
            return True
        buf = ctypes.create_unicode_buffer(length + 1)
        user32.GetWindowTextW(hwnd, buf, length + 1)
        title = buf.value
        if needle in title.lower():
            rect = RECT()
            if user32.GetWindowRect(hwnd, ctypes.byref(rect)):
                w = rect.right - rect.left
                h = rect.bottom - rect.top
                if w >= 200 and h >= 150:
                    matches.append((int(hwnd), title, (rect.left, rect.top, w, h)))
        return True

    user32.EnumWindows(EnumWindowsProc(_callback), 0)
    return matches[0] if matches else None


def record_windows_command(
    command: List[str],
    output_base: Path,
    *,
    window_title: str = "ARA Assessment",
    fps: int = 15,
    wait_window_sec: float = 20.0,
    also_webm: bool = True,
    cwd: Optional[str] = None,
) -> Tuple[int, Dict[str, object]]:
    """Record a live visible Windows Flutter window while running an E2E command."""
    ffmpeg_exe = find_ffmpeg_executable()
    if not ffmpeg_exe:
        raise RuntimeError("ffmpeg executable not found on PATH.")

    output_base.parent.mkdir(parents=True, exist_ok=True)
    raw_mp4 = output_base.with_suffix(".raw.mp4")
    final_mp4 = output_base.with_suffix(".mp4")
    if raw_mp4.exists():
        raw_mp4.unlink()

    child_proc = subprocess.Popen(command, cwd=cwd)

    found_window = None
    deadline = time.time() + max(0.0, wait_window_sec)
    while time.time() < deadline:
        found_window = _find_windows_hwnd_and_rect(window_title)
        if found_window is not None:
            break
        if child_proc.poll() is not None:
            break
        time.sleep(0.4)

    gdigrab_args = ["-f", "gdigrab", "-framerate", str(fps), "-draw_mouse", "1"]
    capture_target = "desktop"
    if found_window is not None:
        _, exact_title, (left, top, w, h) = found_window
        even_w = max(320, (w // 2) * 2)
        even_h = max(240, (h // 2) * 2)
        gdigrab_args += [
            "-offset_x",
            str(max(0, left)),
            "-offset_y",
            str(max(0, top)),
            "-video_size",
            f"{even_w}x{even_h}",
            "-i",
            "desktop",
        ]
        capture_target = f"window:{exact_title} ({left},{top} {even_w}x{even_h})"
    else:
        gdigrab_args += ["-i", "desktop"]

    ffmpeg_cmd = [
        ffmpeg_exe,
        "-y",
        "-hide_banner",
        "-loglevel",
        "error",
        *gdigrab_args,
        "-vf",
        "pad=ceil(iw/2)*2:ceil(ih/2)*2",
        "-c:v",
        "libx264",
        "-pix_fmt",
        "yuv420p",
        "-preset",
        "ultrafast",
        "-crf",
        "23",
        str(raw_mp4),
    ]

    recorder_proc = None
    if child_proc.poll() is None:
        recorder_proc = subprocess.Popen(
            ffmpeg_cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )

    exit_code = child_proc.wait()

    if recorder_proc is not None:
        try:
            if recorder_proc.stdin:
                recorder_proc.stdin.write(b"q\n")
                recorder_proc.stdin.flush()
            recorder_proc.wait(timeout=10)
        except Exception:
            recorder_proc.terminate()
            try:
                recorder_proc.wait(timeout=5)
            except Exception:
                recorder_proc.kill()

    mp4_meta: Dict[str, object] = {}
    webm_path: Optional[Path] = None
    checkpoints: List[str] = []
    if raw_mp4.is_file() and raw_mp4.stat().st_size > 0:
        encode_mp4_from_input(ffmpeg_exe, ["-i", str(raw_mp4)], final_mp4)
        raw_mp4.unlink(missing_ok=True)
        mp4_meta = probe_video_metadata(final_mp4)
        if also_webm:
            webm_path = output_base.with_suffix(".webm")
            encode_webm_from_mp4(ffmpeg_exe, final_mp4, webm_path)
        checkpoints_dst = output_base.parent / f"{output_base.stem}_checkpoints"
        checkpoints = extract_keyframes(ffmpeg_exe, final_mp4, checkpoints_dst, count=4)

    return exit_code, {
        "mode": "record-window",
        "command_exit_code": exit_code,
        "capture_target": capture_target,
        "mp4": str(final_mp4) if final_mp4.is_file() else None,
        "webm": str(webm_path) if webm_path and webm_path.is_file() else None,
        "metadata": mp4_meta,
        "checkpoints": checkpoints,
    }


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="ARA Assessment Flutter E2E dual video recorder (.mp4 + .webm + checkpoints)"
    )
    sub = parser.add_subparsers(dest="subcommand", required=True)

    p_frames = sub.add_parser(
        "encode-frames", help="Encode manifest.json + PNG frames to .mp4 and .webm"
    )
    p_frames.add_argument("--frames-dir", required=True)
    p_frames.add_argument("--output-base", required=True)
    p_frames.add_argument("--no-webm", action="store_true")

    p_win = sub.add_parser(
        "record-window",
        help="Record live visible Windows Flutter app while running an E2E command",
    )
    p_win.add_argument("--output-base", required=True)
    p_win.add_argument("--window-title", default="ARA Assessment")
    p_win.add_argument("--fps", type=int, default=15)
    p_win.add_argument("--wait-window-sec", type=float, default=20.0)
    p_win.add_argument("--cwd", default=None)
    p_win.add_argument("--no-webm", action="store_true")
    p_win.add_argument("cmd", nargs=argparse.REMAINDER)

    p_probe = sub.add_parser("probe", help="Inspect MP4/WebM metadata with ffprobe")
    p_probe.add_argument("--file", required=True)

    args = parser.parse_args(argv)
    if args.subcommand == "encode-frames":
        report = encode_frames_manifest(
            Path(args.frames_dir),
            Path(args.output_base),
            also_webm=not args.no_webm,
        )
        print(json.dumps(report, indent=2))
        meta = report.get("metadata") or {}
        if meta.get("codec") != "h264" or float(meta.get("duration_s") or 0) <= 0:
            return 2
        return 0

    if args.subcommand == "record-window":
        cmd = (
            [c for c in args.cmd if c != "--"]
            if args.cmd and args.cmd[0] == "--"
            else args.cmd
        )
        if not cmd:
            raise SystemExit("record-window requires a command after --")
        code, report = record_windows_command(
            cmd,
            Path(args.output_base),
            window_title=args.window_title,
            fps=args.fps,
            wait_window_sec=args.wait_window_sec,
            also_webm=not args.no_webm,
            cwd=args.cwd,
        )
        print(json.dumps(report, indent=2))
        return code

    if args.subcommand == "probe":
        print(json.dumps(probe_video_metadata(Path(args.file)), indent=2))
        return 0

    return 1


if __name__ == "__main__":
    sys.exit(main())
