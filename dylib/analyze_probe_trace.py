#!/usr/bin/env python3
"""Validate and summarize binary traces from the 8BP dynamic probe.

The ctypes layout is derived from ProbeLayout.h so there is one source of truth
for field names, nesting, and record size. No third-party modules are needed.
"""
from __future__ import annotations

import argparse
import ctypes
import json
import math
import re
import statistics
import sys
from pathlib import Path
from typing import Any, Iterable, Iterator


PRIMITIVES = {
    "double": ctypes.c_double,
    "uint64_t": ctypes.c_uint64,
    "uint32_t": ctypes.c_uint32,
    "char": ctypes.c_char,
}
ARRAY_COUNTS = {"kProbeMaxBalls": 16, "kProbeMaxPotted": 16}


def load_layout(header_path: Path | None = None) -> tuple[dict[str, type[ctypes.Structure]], dict[str, int]]:
    header_path = header_path or Path(__file__).with_name("ProbeLayout.h")
    text = header_path.read_text(encoding="utf-8")
    raw: dict[str, list[tuple[str, str, str | None]]] = {}
    for name, body in re.findall(r"struct (\w+) \{(.*?)\n\};", text, re.S):
        fields = []
        for line in body.splitlines():
            line = line.split("//", 1)[0].strip()
            if not line or line.startswith("#"):
                continue
            match = re.match(r"(\w+)\s+(\w+)(?:\[(\w+)\])?;", line)
            if not match:
                raise ValueError(f"cannot parse {name}: {line!r}")
            typ, member, count = match.groups()
            fields.append((typ, member, count))
        raw[name] = fields

    classes: dict[str, type[ctypes.Structure]] = {}
    for name, fields in raw.items():
        c_fields: list[tuple[str, Any]] = []
        for typ, member, count in fields:
            if typ in PRIMITIVES:
                ctype: Any = PRIMITIVES[typ]
            elif typ in classes:
                ctype = classes[typ]
            else:
                raise ValueError(f"{name}.{member}: unknown type {typ}")
            if count:
                count_value = int(count) if count.isdigit() else ARRAY_COUNTS[count]
                ctype *= count_value
            c_fields.append((member, ctype))
        classes[name] = type(name, (ctypes.Structure,), {"_fields_": c_fields})
    sizes = {name: ctypes.sizeof(cls) for name, cls in classes.items()}
    return classes, sizes


CLASSES, SIZES = load_layout()
FileHeader = CLASSES["ProbeFileHeader"]
Record = CLASSES["ProbeRecord"]


def _flatten_struct(value: ctypes.Structure, prefix: str, output: dict[str, Any]) -> None:
    for name, ctype in value._fields_:
        member = getattr(value, name)
        key = prefix + name
        if isinstance(member, ctypes.Structure):
            _flatten_struct(member, key + ".", output)
        elif isinstance(member, ctypes.Array):
            if ctype._type_ is not None and issubclass(ctype._type_, ctypes.Structure):
                for index, item in enumerate(member):
                    _flatten_struct(item, f"{key}[{index}].", output)
            else:
                output[key] = list(member)
        else:
            output[key] = member


def flatten_record(record: ctypes.Structure) -> dict[str, Any]:
    output: dict[str, Any] = {}
    _flatten_struct(record, "", output)
    return output


def read_header(path: Path) -> tuple[dict[str, Any], int]:
    with path.open("rb") as stream:
        raw = stream.read(ctypes.sizeof(FileHeader))
    if len(raw) != ctypes.sizeof(FileHeader):
        raise ValueError(f"{path}: shorter than the trace header")
    header = FileHeader.from_buffer_copy(raw)
    magic = bytes(header.magic)
    if magic != b"8BPTRC04":
        raise ValueError(f"{path}: bad magic {magic!r}")
    if header.version != 1:
        raise ValueError(f"{path}: unsupported format version {header.version}")
    if header.headerBytes != ctypes.sizeof(FileHeader):
        raise ValueError(f"{path}: header bytes {header.headerBytes}, expected {ctypes.sizeof(FileHeader)}")
    if header.recordBytes != ctypes.sizeof(Record):
        raise ValueError(f"{path}: record bytes {header.recordBytes}, expected {ctypes.sizeof(Record)}")
    info = {
        "magic": magic.decode("ascii"),
        "version": header.version,
        "headerBytes": header.headerBytes,
        "recordBytes": header.recordBytes,
        "sampleHz": header.sampleHz,
        "sessionId": f"{header.sessionId:016x}",
        "wallStartNs": header.wallStartNs,
        "monoStartNs": header.monoStartNs,
    }
    return info, len(raw)


def iter_records(path: Path) -> Iterator[tuple[dict[str, Any], bytes]]:
    _, offset = read_header(path)
    record_bytes = ctypes.sizeof(Record)
    with path.open("rb") as stream:
        stream.seek(offset)
        while True:
            raw = stream.read(record_bytes)
            if not raw:
                return
            if len(raw) != record_bytes:
                return
            yield flatten_record(Record.from_buffer_copy(raw)), raw


def analyze(paths: Iterable[Path]) -> dict[str, Any]:
    files: list[dict[str, Any]] = []
    stats: dict[str, dict[str, Any]] = {}
    all_times: list[int] = []
    sessions: set[str] = set()
    total_records = 0
    for path in paths:
        size = path.stat().st_size
        header, offset = read_header(path)
        record_bytes = ctypes.sizeof(Record)
        complete = (size - offset) // record_bytes
        trailing = (size - offset) % record_bytes
        times: list[int] = []
        balls_seen: set[int] = set()
        gm_count = table_count = guide_count = english_count = control_count = 0
        max_balls = max_potted = 0
        sample_no_gaps = missing_samples = non_monotonic = 0
        previous_sample_no = previous_mono = None
        for record, _ in iter_records(path):
            flat = record if isinstance(record, dict) else flatten_record(record)
            mono = flat["monotonicNs"]
            sample_no = flat["sampleNo"]
            if previous_sample_no is not None and sample_no > previous_sample_no + 1:
                sample_no_gaps += 1
                missing_samples += sample_no - previous_sample_no - 1
            if previous_mono is not None and mono <= previous_mono:
                non_monotonic += 1
            previous_sample_no, previous_mono = sample_no, mono
            times.append(mono)
            gm_count += bool(flat["gmAddress"])
            table_count += bool(flat["tableAddress"])
            guide_count += bool(flat["guideAddress"])
            english_count += bool(flat["englishAddress"])
            control_count += bool(flat["ballControlAddress"])
            max_balls = max(max_balls, flat["sampledBalls"])
            max_potted = max(max_potted, flat["pottedCount"])
            for index in range(16):
                if flat[f"balls[{index}].address"]:
                    balls_seen.add(index)
            for key, value in flat.items():
                if key.endswith(".address"):
                    continue
                if not isinstance(value, (int, float)):
                    continue
                state = stats.setdefault(key, {
                    "count": 0, "changes": 0, "min": None, "max": None,
                    "first": value, "last": value, "numeric": True,
                })
                state["count"] += 1
                if state["count"] > 1 and value != state["last"]:
                    state["changes"] += 1
                state["last"] = value
                if isinstance(value, float) and not math.isfinite(value):
                    state["numeric"] = False
                elif state["numeric"]:
                    state["min"] = value if state["min"] is None else min(state["min"], value)
                    state["max"] = value if state["max"] is None else max(state["max"], value)
        intervals = [b - a for a, b in zip(times, times[1:]) if b > a]
        median_ns = statistics.median(intervals) if intervals else None
        sessions.add(header["sessionId"])
        total_records += complete
        all_times.extend(times)
        files.append({
            "path": str(path),
            "bytes": size,
            "completeRecords": complete,
            "trailingBytes": trailing,
            "header": header,
            "durationSeconds": (times[-1] - times[0]) / 1e9 if len(times) > 1 else 0,
            "observedMedianHz": round(1e9 / median_ns, 3) if median_ns else None,
            "maxIntervalSeconds": max(intervals) / 1e9 if intervals else None,
            "sampleNumberGaps": sample_no_gaps,
            "missingSampleNumbers": missing_samples,
            "nonIncreasingMonotonicTimestamps": non_monotonic,
            "gmPresent": gm_count,
            "tablePresent": table_count,
            "guidePresent": guide_count,
            "englishPresent": english_count,
            "controlPresent": control_count,
            "maxBalls": max_balls,
            "ballArraySlotsSeen": sorted(balls_seen),
            "maxPotted": max_potted,
        })
    changing = {
        key: {k: value[k] for k in ("changes", "first", "last", "min", "max")}
        for key, value in stats.items() if value["changes"] > 0
    }
    return {
        "files": files,
        "totalRecords": total_records,
        "sessions": sorted(sessions),
        "durationSeconds": (max(all_times) - min(all_times)) / 1e9 if len(all_times) > 1 else 0,
        "layout": {"headerBytes": ctypes.sizeof(FileHeader), "recordBytes": ctypes.sizeof(Record)},
        "fieldCount": len(stats),
        "changingFieldCount": len(changing),
        "changingFields": changing,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("traces", nargs="+", type=Path)
    parser.add_argument("--json", type=Path, help="write the full summary here")
    parser.add_argument("--quiet", action="store_true")
    args = parser.parse_args()
    paths: list[Path] = []
    for item in args.traces:
        if item.is_dir():
            paths.extend(sorted(item.glob("*.bin")))
        else:
            paths.append(item)
    if not paths:
        parser.error("no .bin trace files found")
    summary = analyze(paths)
    if args.json:
        args.json.write_text(json.dumps(summary, indent=2, allow_nan=True), encoding="utf-8")
    if not args.quiet:
        print(f"layout: {summary['layout']['headerBytes']}-byte header, {summary['layout']['recordBytes']}-byte records")
        print(f"records: {summary['totalRecords']}, fields: {summary['fieldCount']}, changing: {summary['changingFieldCount']}")
        for item in summary["files"]:
            print(f"{item['path']}: {item['completeRecords']} records, {item['durationSeconds']:.2f}s, "
                  f"{item['observedMedianHz'] or 0:.1f} Hz, trailing={item['trailingBytes']} bytes, "
                  f"sample gaps={item['sampleNumberGaps']} (missing {item['missingSampleNumbers']}), "
                  f"non-increasing timestamps={item['nonIncreasingMonotonicTimestamps']}, "
                  f"GM={item['gmPresent']}, table={item['tablePresent']}, guide={item['guidePresent']}, "
                  f"English={item['englishPresent']}, ballControl={item['controlPresent']}, "
                  f"balls<={item['maxBalls']}, potted<={item['maxPotted']}")
        candidates = sorted(summary["changingFields"].items(), key=lambda kv: (-kv[1]["changes"], kv[0]))
        print("most frequently changing fields:")
        for key, state in candidates[:40]:
            print(f"  {state['changes']:5d}  {key}: {state['first']!r} -> {state['last']!r} (min {state['min']!r}, max {state['max']!r})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
