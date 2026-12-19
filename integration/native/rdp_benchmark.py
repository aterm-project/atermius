#!/usr/bin/env python3
"""Measure the Windows engine against the FreeRDP drag/refresh fixture."""
import argparse
import ctypes as c
import json
from pathlib import Path
# Importing socket initializes Winsock for the standalone FreeRDP client.
import socket
import statistics
import time


def engine(path):
    dll = c.CDLL(str(path.resolve()))
    handle = c.c_void_p
    words = c.POINTER(c.c_uint32)
    for name, result, arguments in (
        ("create_ex", handle, (c.c_char_p, c.c_int, c.c_char_p, c.c_char_p, c.c_char_p, c.c_char_p)),
        ("connect", c.c_int, (handle,)),
        ("poll", c.c_int, (handle,)),
        ("error", c.c_uint32, (handle,)),
        ("frame", c.POINTER(c.c_uint8), (handle, words)),
        ("mouse", c.c_int, (handle, c.c_int, c.c_int, c.c_uint32)),
        ("graphics", c.c_int, (handle, words, c.c_uint32)),
        ("free", None, (handle,)),
    ):
        function = getattr(dll, "aterm_rdp_" + name)
        function.restype = result
        function.argtypes = arguments
        setattr(dll, name, function)
    return dll


def measure(dll, host, port, pin, graphics, work, frames):
    config = f"version=1\naudio=2\nclipboard=0\nwidth=1920\nheight=1080\ngraphics={graphics}\n"
    session = dll.create_ex(host.encode(), port, b"fixture", b"", pin.encode(), config.encode())
    if not session:
        raise RuntimeError("Could not create benchmark session")
    stats = (c.c_uint32 * 14)()
    frame = (c.c_uint32 * 4)()

    def read_tag():
        if dll.poll(session) != 1:
            dll.graphics(session, stats, len(stats))
            raise RuntimeError(f"Session stopped: {dll.error(session):08x}, graphics={list(stats)}")
        bgra = dll.frame(session, frame)
        if not bgra or frame[0] != 1920 or frame[1] != 1080 or frame[3] < 2:
            return None
        return sum(
            int(bgra[8 * frame[2] + (bit * 16 + 8) * 4] >= 128) << bit
            for bit in range(10)
        )

    def wait_for(tag, timeout):
        end = time.perf_counter() + timeout
        while time.perf_counter() < end:
            if read_tag() == tag:
                return
            time.sleep(.001)
        dll.graphics(session, stats, len(stats))
        raise RuntimeError(f"Timed out waiting for tag {tag}; frame={list(frame)}, graphics={list(stats)}")

    try:
        if dll.connect(session) != 1:
            raise RuntimeError(f"Connection failed: {dll.error(session):08x}")
        wait_for(0, 10)
        phase = 1 if work == "drag" else 2
        for tag in range(1, 9):
            if dll.mouse(session, phase, tag, 0) != 1:
                raise RuntimeError("Could not send warm-up input")
            wait_for(tag, 3)
        dll.graphics(session, stats, len(stats))
        before = tuple(stats)
        start = time.perf_counter()
        cpu_start = time.process_time()
        sent = {}
        latencies = {}
        interval = 1 / 30
        end = start + frames * interval
        next_index = 0
        window_cpu = None
        timely = 0
        while time.perf_counter() < end + 2:
            now = time.perf_counter()
            if next_index < frames and now >= start + next_index * interval:
                tag = next_index + 9
                sent[tag] = now
                if dll.mouse(session, phase, tag, 0) != 1:
                    raise RuntimeError("Could not send benchmark input")
                next_index += 1
            tag = read_tag()
            if tag in sent and tag not in latencies:
                latencies[tag] = time.perf_counter() - sent[tag]
            if now >= end:
                if window_cpu is None:
                    window_cpu = time.process_time() - cpu_start
                    timely = len(latencies)
                if len(latencies) == frames or tag == frames + 8:
                    break
            time.sleep(.001)
        if window_cpu is None:
            raise RuntimeError("Benchmark sampling window was missed")
        dll.graphics(session, stats, len(stats))
        if graphics != "legacy" and (not stats[2] or not stats[4] or not stats[6] + stats[7] + stats[8]):
            raise RuntimeError(f"Requested AVC but observed no AVC samples: {list(stats)}")
        if not latencies:
            raise RuntimeError("No completed frames")
        ordered = sorted(latencies.values())
        return {
            "graphics": graphics, "workload": work, "desktop": [frame[0], frame[1]],
            "target_fps": 30, "sent": len(sent), "observed": len(latencies),
            "observed_within_window": timely, "engine_fps": round(timely / (frames * interval), 2),
            "process_cpu_one_core_percent": round(100 * window_cpu / (frames * interval), 2),
            "input_to_engine_frame_p50_ms": round(1000 * statistics.median(ordered), 2),
            "input_to_engine_frame_p95_ms": round(1000 * ordered[(95 * len(ordered) - 1) // 100], 2),
            "gfx_version": hex(stats[2]), "gfx_flags": hex(stats[3]),
            "codec": hex(stats[4]), "dxva_samples": stats[6] - before[6],
            "software_samples": stats[7] - before[7], "unclassified_dxgi_samples": stats[8] - before[8],
            "hardware_setup_hresult": hex(stats[11]),
        }
    finally:
        dll.free(session)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dll", type=Path)
    parser.add_argument("host")
    parser.add_argument("port", type=int)
    parser.add_argument("pin", help="SHA-256 fingerprint of the fixture certificate")
    parser.add_argument("--frames", type=int, default=240)
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--graphics", nargs="+", choices=["legacy", "auto", "avc420", "avc444", "software"],
                        default=["legacy", "auto", "avc420", "software"])
    args = parser.parse_args()
    if not 30 <= args.frames <= 1000 or args.runs < 1:
        parser.error("Use 30–1000 frames and at least one run.")
    socket.getaddrinfo(args.host, args.port, type=socket.SOCK_STREAM)
    dll = engine(args.dll)
    for run in range(args.runs):
        modes = args.graphics if run % 2 == 0 else reversed(args.graphics)
        for mode in modes:
            for workload in ("drag", "refresh"):
                result = measure(dll, args.host, args.port, args.pin, mode, workload, args.frames)
                print(json.dumps({"run": run + 1, **result}), flush=True)


if __name__ == "__main__":
    main()
