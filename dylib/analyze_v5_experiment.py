#!/usr/bin/env python3
"""Correlate the v5 JSONL intervention log with the unchanged v4 trace.

Answers one question per armed trial: did the written guideAimAngle survive to
release, and did the cue ball launch along the requested heading?
"""
from __future__ import annotations

import argparse
import ctypes
import json
import math
from pathlib import Path
from typing import Any, Iterable

from analyze_probe_trace import Record, read_header


PRODUCT = "EightBallDynamicProbe-v5"
TRACE_PREFIX = "8bp_trace_"
TWOPI = 2.0 * math.pi
READBACK_MATCH_RAD = 1.0e-4
LAUNCH_MATCH_DEG = 1.0
TRIAL_KINDS = ("control", "write_minus45", "write_plus45")


def normalize_rad(value: float) -> float:
    wrapped = math.fmod(value, TWOPI)
    if wrapped < 0.0:
        wrapped += TWOPI
    if wrapped >= TWOPI:
        wrapped -= TWOPI
    return wrapped


def signed_delta_rad(source: float, target: float) -> float:
    return math.atan2(math.sin(target - source), math.cos(target - source))


def signed_delta_deg(source: float, target: float) -> float:
    return math.degrees(signed_delta_rad(source, target))


def finite_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def read_events(path: Path) -> list[dict[str, Any]]:
    events: list[dict[str, Any]] = []
    for line_no, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip():
            continue
        try:
            item = json.loads(line)
        except json.JSONDecodeError as error:
            raise ValueError(f"{path}:{line_no}: invalid JSON: {error}") from error
        if not isinstance(item, dict):
            raise ValueError(f"{path}:{line_no}: event is not an object")
        events.append(item)
    if not events:
        raise ValueError(f"{path}: no events")
    return events


def trial_windows(events: list[dict[str, Any]]) -> list[tuple[int, int, int]]:
    """Return (trialId, first wanted sample, last wanted sample)."""
    windows: list[tuple[int, int, int]] = []
    for event in events:
        name = event.get("event")
        if name not in ("trial_triggered_write", "trial_triggered_control"):
            continue
        trial_id = int(event["trialId"])
        start = int(event["sampleNo"])
        end = start + 180  # Covers the v5 1.5 s no-launch ceiling at nominal rate.
        if name == "trial_triggered_write":
            want = event.get("releaseSample")
            if isinstance(want, int):
                end = max(end, want)
        windows.append((trial_id, start, end))
    for event in events:
        if event.get("event") == "motion_observed":
            trial_id = int(event["trialId"])
            launch = int(event["launchSample"])
            for index, (wanted_id, start, end) in enumerate(windows):
                if wanted_id == trial_id:
                    windows[index] = (wanted_id, start, max(end, launch))
    for event in events:
        if event.get("event") == "release_observed":
            trial_id = int(event["trialId"])
            release = int(event["releaseSample"])
            for index, (wanted_id, start, end) in enumerate(windows):
                if wanted_id == trial_id:
                    windows[index] = (wanted_id, start, max(end, release))
    triggered_ids = {trial_id for trial_id, _, _ in windows}
    for index, event in enumerate(events):
        if event.get("event") != "trial_armed" or int(event["trialId"]) in triggered_ids:
            continue
        trial_id = int(event["trialId"])
        start = int(event["sampleNo"])
        end = (1 << 63) - 1
        for later in events[index + 1:]:
            later_name = later.get("event")
            if later_name == "trial_armed" or (
                later_name in ("trial_cancelled", "trial_aborted")
                and int(later.get("trialId", -1)) == trial_id
            ):
                # Cancellation is written at the last sample before the switch flips.
                end = int(later["sampleNo"])
                break
        windows.append((trial_id, start, end))
    return windows


def in_wanted(sample_no: int, windows: Iterable[tuple[int, int, int]]) -> bool:
    return any(start <= sample_no <= end for _, start, end in windows)


def read_trace(
    directory: Path, trace_prefix: str, expected_session: str, windows: list[tuple[int, int, int]]
) -> tuple[dict[int, dict[str, Any]], dict[str, Any]]:
    paths = sorted(directory.glob(trace_prefix + "*.bin"))
    if not paths:
        raise ValueError(f"{directory}: no traces matching {trace_prefix}*.bin")
    wanted: dict[int, dict[str, Any]] = {}
    files: list[dict[str, Any]] = []
    previous_sample: int | None = None
    previous_mono: int | None = None
    total = 0
    gaps = reversals = 0
    first_sample = last_sample = None
    first_mono = last_mono = None
    for path in paths:
        header, offset = read_header(path)
        if header["sessionId"] != expected_session:
            raise ValueError(f"{path}: session {header['sessionId']} != event log {expected_session}")
        payload = path.stat().st_size - offset
        record_bytes = ctypes.sizeof(Record)
        complete, trailing = divmod(payload, record_bytes)
        if trailing:
            raise ValueError(f"{path}: {trailing} trailing bytes")
        count = 0
        with path.open("rb") as stream:
            stream.seek(offset)
            while True:
                raw = stream.read(record_bytes)
                if not raw:
                    break
                if len(raw) != record_bytes:
                    raise ValueError(f"{path}: short record")
                record = Record.from_buffer_copy(raw)
                sample_no = int(record.sampleNo)
                mono = int(record.monotonicNs)
                count += 1
                total += 1
                if first_sample is None:
                    first_sample = sample_no
                    first_mono = mono
                if previous_sample is not None:
                    if sample_no != previous_sample + 1:
                        gaps += 1
                    if mono <= previous_mono:
                        reversals += 1
                previous_sample, previous_mono = sample_no, mono
                last_sample, last_mono = sample_no, mono
                if in_wanted(sample_no, windows):
                    cue = None
                    cue_count = min(int(record.sampledBalls), 16)
                    for index in range(cue_count):
                        ball = record.balls[index]
                        if int(ball.number) != 0:
                            continue
                        if int(ball.state) not in (1, 2):
                            continue
                        speed = math.hypot(ball.velocityX, ball.velocityY)
                        if speed > 0.5 and (cue is None or speed > cue["speed"]):
                            cue = {"speed": speed, "vx": ball.velocityX, "vy": ball.velocityY}
                    wanted[sample_no] = {
                        "mono": mono,
                        "wall": int(record.wallclockNs),
                        "guide": float(record.guideAimAngle),
                        "powerMode": bool(record.cue.powerMode != 0.0),
                        "power": float(record.cue.power),
                        "gameMode": int(record.game.gameMode),
                        "player": int(record.playerAddress),
                        "lastPlayer": int(record.lastPlayerAddress),
                        "entered": bool(record.game.hasEnteredPlayerTurn != 0.0),
                        "guideAddress": int(record.guideAddress),
                        "cueAddress": int(record.cueAddress),
                        "cue": cue,
                    }
        files.append({
            "name": path.name,
            "bytes": path.stat().st_size,
            "records": count,
            "headerBytes": offset,
            "recordBytes": record_bytes,
        })
    return wanted, {
        "files": files,
        "totalRecords": total,
        "firstSample": first_sample,
        "lastSample": last_sample,
        "sampleNumberGaps": gaps,
        "nonIncreasingMonotonicSteps": reversals,
        "elapsedSeconds": (last_mono - first_mono) / 1e9 if first_mono is not None else None,
    }


def build_trials(events: list[dict[str, Any]]) -> list[dict[str, Any]]:
    trials: dict[int, dict[str, Any]] = {}
    for event in events:
        name = event.get("event")
        if name == "trial_armed":
            trial_id = int(event["trialId"])
            trials[trial_id] = {
                "trialId": trial_id,
                "kind": event.get("kind"),
                "offsetDeg": event.get("offsetDeg"),
                "armed": event,
                "trigger": None,
                "release": None,
                "motion": None,
                "cancelled": None,
                "endedNoLaunch": None,
                "aborted": None,
            }
        elif name in ("trial_triggered_write", "trial_triggered_control", "trial_cancelled", "trial_aborted"):
            trial_id = int(event["trialId"])
            if trial_id not in trials:
                raise ValueError(f"event {name} references unknown trial {trial_id}")
            key = {
                "trial_triggered_write": "trigger",
                "trial_triggered_control": "trigger",
                "trial_cancelled": "cancelled",
                "trial_aborted": "aborted",
            }[name]
            if trials[trial_id][key] is not None:
                raise ValueError(f"trial {trial_id}: duplicate {key}")
            trials[trial_id][key] = event
        elif name in ("release_observed", "motion_observed", "trial_ended_no_launch"):
            trial_id = int(event["trialId"])
            if trial_id not in trials:
                raise ValueError(f"event {name} references unknown trial {trial_id}")
            key = {"release_observed": "release", "motion_observed": "motion", "trial_ended_no_launch": "endedNoLaunch"}[name]
            trials[trial_id][key] = event
    return [trials[key] for key in sorted(trials)]


def plausible_data_pointer(value: int) -> bool:
    return 0x100000000 <= value < 0x0001000000000000 and (value & 7) == 0


def diagnose_armed_window(
    trial: dict[str, Any], trace: dict[int, dict[str, Any]], allowed_modes: Iterable[int]
) -> dict[str, Any]:
    """Explain why an armed trial produced no trigger using the sampled records."""
    start = int(trial["armed"]["sampleNo"])
    samples: list[dict[str, Any]] = []
    expected = start
    for sample_no in sorted(trace):
        if sample_no < expected:
            continue
        if sample_no != expected:
            break
        samples.append(trace[sample_no])
        expected += 1
    allowed = sorted(set(int(mode) for mode in allowed_modes))
    modes: dict[str, int] = {}
    for sample in samples:
        key = str(sample["gameMode"])
        modes[key] = modes.get(key, 0) + 1
    edges: list[dict[str, Any]] = []
    for index, (previous, current) in enumerate(zip(samples, samples[1:]), 1):
        if not current["powerMode"] or previous["powerMode"]:
            continue
        game_mode_accepted = current["gameMode"] in allowed
        local_player = current["player"] != 0 and current["lastPlayer"] == current["player"]
        entered_turn = current["entered"]
        cue_pointer = plausible_data_pointer(current["cueAddress"])
        guide_pointer = plausible_data_pointer(current["guideAddress"])
        edges.append({
            "sampleNo": start + index,
            "monoDeltaMs": (current["mono"] - samples[0]["mono"]) / 1e6,
            "gameMode": current["gameMode"],
            "gameModeAccepted": game_mode_accepted,
            "localPlayerMatches": local_player,
            "enteredPlayerTurn": entered_turn,
            "cueAddressPlausible": cue_pointer,
            "guideAddressPlausible": guide_pointer,
            "allGatesPassed": game_mode_accepted and local_player and entered_turn and cue_pointer and guide_pointer,
        })
    return {
        "armedSample": start,
        "samplesObserved": len(samples),
        "elapsedSeconds": (samples[-1]["mono"] - samples[0]["mono"]) / 1e9 if samples else None,
        "allowedGameModesAtRuntime": allowed,
        "observedGameModes": modes,
        "gameModeAcceptedSamples": sum(sample["gameMode"] in allowed for sample in samples),
        "powerModeActiveSamples": sum(sample["powerMode"] for sample in samples),
        "powerRisingEdgesObserved": len(edges),
        "risingEdgesPassingAllGates": sum(edge["allGatesPassed"] for edge in edges),
        "risingEdges": edges,
    }


def analyze_trial(
    trial: dict[str, Any], trace: dict[int, dict[str, Any]], allowed_modes: Iterable[int] = ()
) -> dict[str, Any]:
    trigger = trial["trigger"]
    result: dict[str, Any] = {
        "trialId": trial["trialId"],
        "kind": trial["kind"],
        "offsetDeg": trial["offsetDeg"],
        "triggered": trigger is not None,
        "writePerformed": bool(trigger and trigger.get("writePerformed")),
    }
    if trigger is None:
        result["outcome"] = "cancelled_before_trigger" if trial["cancelled"] else "armed_not_triggered"
        result["gateDiagnostics"] = diagnose_armed_window(trial, trace, allowed_modes)
        return result
    if trial.get("aborted") is not None:
        result["outcome"] = "aborted_invalid_angle"
        return result

    is_write = result["writePerformed"]
    trigger_sample = int(trigger["sampleNo"])
    record = trace.get(trigger_sample)
    if record is None:
        result["outcome"] = "trace_missing_trigger"
        return result
    trigger_guide = record["guide"]
    result.update({
        "triggerSample": trigger_sample,
        "triggerGameMode": record["gameMode"],
        "triggerLocalPlayer": record["lastPlayer"] == record["player"] and record["player"] != 0,
        "triggerEnteredPlayerTurn": record["entered"],
        "triggerPowerMode": record["powerMode"],
        "aimImmediatelyAfterTriggerRad": trigger_guide,
    })
    release = trial["release"]
    motion = trial["motion"]
    if is_write:
        requested = float(trigger["requestedAimRad"])
        baseline = float(trigger["baselineAimNormalizedRad"])
        result.update({
            "baselineRad": baseline,
            "requestedRad": requested,
            "requestedOffsetFromBaselineDeg": signed_delta_deg(baseline, requested),
            "eventPreWriteRad": trigger.get("preWriteReadbackRad"),
            "eventPostWriteRad": trigger.get("postWriteReadbackRad"),
            "immediateReadbackMatchesRequested": abs(signed_delta_rad(requested, trigger_guide)) <= READBACK_MATCH_RAD,
            "immediateReadbackErrorRad": signed_delta_rad(requested, trigger_guide),
        })
        armed_offset = math.radians(float(trial.get("offsetDeg") or 0.0))
        result["requestedMatchesArmedOffset"] = abs(signed_delta_rad(baseline + armed_offset, requested)) <= READBACK_MATCH_RAD
        if result["requestedOffsetFromBaselineDeg"] * (trial.get("offsetDeg") or 0.0) <= 0:
            result["requestedMatchesArmedOffset"] = False
    else:
        baseline = float(trigger["baselineAimNormalizedRad"])
        result["baselineRad"] = baseline

    if release is None:
        if trial["endedNoLaunch"] is not None:
            result["outcome"] = "released_no_motion"
        else:
            result["outcome"] = "trigger_only_no_release_event"
        return result
    release_sample = int(release["releaseSample"])
    result["releaseSample"] = release_sample
    result["samplesFromTriggerToRelease"] = release_sample - trigger_sample
    if release_sample < trigger_sample:
        result["outcome"] = "invalid_release_order"
        return result

    interval_samples = [sample for sample in range(trigger_sample, release_sample + 1) if sample in trace]
    interval = [trace[sample] for sample in interval_samples]
    if not interval:
        result["outcome"] = "trace_missing_interval"
        return result
    result["traceSamplesInPull"] = len(interval)
    result["traceHasContinuousPullSamples"] = len(interval) == release_sample - trigger_sample + 1
    if is_write:
        requested = result["requestedRad"]
        first_bad = None
        for offset, (sample_no, sample) in enumerate(zip(interval_samples, interval)):
            if abs(signed_delta_rad(requested, normalize_rad(sample["guide"]))) > READBACK_MATCH_RAD:
                first_bad = (offset, sample_no, sample)
                break
        held_at_release = abs(signed_delta_rad(requested, normalize_rad(interval[-1]["guide"]))) <= READBACK_MATCH_RAD
        held_suffix = 0
        for sample in reversed(interval):
            if abs(signed_delta_rad(requested, normalize_rad(sample["guide"]))) > READBACK_MATCH_RAD:
                break
            held_suffix += 1
        result.update({
            "readbackHeldAtRelease": held_at_release,
            "aimAtReleaseRawRad": interval[-1]["guide"],
            "aimAtReleaseNormalizedRad": normalize_rad(interval[-1]["guide"]),
            "readbackMatchedEveryPullSample": first_bad is None,
            "traceConsecutiveHeldSamplesAtRelease": held_suffix,
        })
        if first_bad is not None:
            bad_offset, bad_sample_no, bad_sample = first_bad
            result.update({
                "firstReadbackDeviationOffsetSamples": bad_offset,
                "firstReadbackDeviationSample": bad_sample_no,
                "firstReadbackDeviationDeltaMs": (bad_sample["mono"] - interval[0]["mono"]) / 1e6,
                "firstReadbackDeviationCircularErrorRad": signed_delta_rad(requested, normalize_rad(bad_sample["guide"])),
            })
    else:
        result.update({
            "aimAtReleaseRawRad": interval[-1]["guide"],
            "aimAtReleaseNormalizedRad": normalize_rad(interval[-1]["guide"]),
        })

    if motion is None:
        result["outcome"] = "released_no_motion"
        return result
    launch_sample = int(motion["launchSample"])
    launch = trace.get(launch_sample)
    if launch is None or launch["cue"] is None:
        result["outcome"] = "trace_missing_launch"
        return result
    heading = math.atan2(launch["cue"]["vy"], launch["cue"]["vx"])
    heading_deg = math.degrees(heading)
    baseline_deg = math.degrees(baseline)
    result.update({
        "launchSample": launch_sample,
        "launchSpeed": launch["cue"]["speed"],
        "launchHeadingRad": heading,
        "launchHeadingDeg": heading_deg,
        "launchVsBaselineErrorDeg": signed_delta_deg(baseline, heading),
    })
    matches_baseline = abs(signed_delta_deg(baseline, heading)) <= LAUNCH_MATCH_DEG
    if is_write:
        requested = result["requestedRad"]
        launch_error = signed_delta_deg(requested, heading)
        matches_requested = abs(launch_error) <= LAUNCH_MATCH_DEG
        held = result.get("readbackHeldAtRelease", False)
        result.update({
            "launchVsRequestedErrorDeg": launch_error,
            "launchMatchesRequested": matches_requested,
            "launchMatchesOriginalBaseline": matches_baseline,
        })
        if held and matches_requested:
            result["outcome"] = "authority_confirmed" if result.get("readbackMatchedEveryPullSample") else "authority_confirmed_after_transient_readback_change"
        elif not held and matches_baseline:
            result["outcome"] = "readback_reverted_launch_followed_original"
        elif not held and matches_requested:
            result["outcome"] = "launch_followed_requested_despite_readback_change"
        elif held and matches_baseline:
            result["outcome"] = "readback_persisted_but_launch_followed_original"
        else:
            result["outcome"] = "unexpected_heading"
    else:
        result["launchMatchesBaseline"] = matches_baseline
        result["outcome"] = "control_baseline_captured" if matches_baseline else "control_unexpected_heading"
    return result


def overall_verdict(results: list[dict[str, Any]]) -> dict[str, Any]:
    writes = [item for item in results if item.get("writePerformed")]
    controls = [item for item in results if item.get("outcome") == "control_baseline_captured"]
    outcomes = {kind: [] for kind in TRIAL_KINDS}
    for item in results:
        outcomes.setdefault(str(item.get("kind")), []).append(item.get("outcome"))
    # A write with no launched shot has no heading to assess. Keep it visible
    # in the counts without turning unanimous launched-write evidence into "mixed".
    no_launch_evidence = {"trigger_only_no_release_event", "released_no_motion"}
    completed_write = [item for item in writes if item.get("outcome") not in no_launch_evidence]
    if not results:
        verdict = "no_trials_captured"
    elif not completed_write:
        verdict = "control_only_or_no_completed_write"
    else:
        kinds = {item["outcome"] for item in completed_write}
        if kinds <= {"authority_confirmed", "authority_confirmed_after_transient_readback_change"}:
            verdict = "aim_write_changed_launch_heading"
        elif any(kind.startswith("readback_reverted") for kind in kinds):
            verdict = "aim_readback_reverted_before_release"
        elif "readback_persisted_but_launch_followed_original" in kinds:
            verdict = "aim_readback_persisted_but_launch_followed_original"
        else:
            verdict = "mixed_or_inconclusive"
    return {
        "verdict": verdict,
        "controlsCaptured": len(controls),
        "writeTrialsTriggered": len(writes),
        "writeTrialsCompleted": len(completed_write),
        "writesWithoutLaunchEvidence": len(writes) - len(completed_write),
        "outcomesByKind": outcomes,
        "trialMatrixCaptured": {kind: False for kind in TRIAL_KINDS},
    }


def analyze(events_path: Path, trace_directory: Path | None = None) -> dict[str, Any]:
    events = read_events(events_path)
    configured = next((item for item in events if item.get("event") == "session_configured"), None)
    if configured is None:
        raise ValueError("event log has no session_configured record")
    if configured.get("product") != PRODUCT:
        raise ValueError(f"unexpected product {configured.get('product')!r}")
    if configured.get("mode") != "aim_write_single_step":
        raise ValueError(f"unexpected experiment mode {configured.get('mode')!r}")
    session_id = str(configured["sessionIdHex"])
    windows = trial_windows(events)
    directory = trace_directory or events_path.parent
    trace_prefix = TRACE_PREFIX + events_path.name[len("8bp_v5_events_"):-len(".jsonl")] + "_"
    trace, integrity = read_trace(directory, trace_prefix, session_id, windows)
    trials = build_trials(events)
    allowed_modes: list[int] = []
    if isinstance(configured.get("allowedGameModes"), list):
        allowed_modes = [int(mode) for mode in configured["allowedGameModes"]]
    elif isinstance(configured.get("allowedGameMode"), (int, float)):
        allowed_modes = [int(configured["allowedGameMode"])]
    results = [analyze_trial(item, trace, allowed_modes) for item in trials]
    all_write_events = [item for item in events if item.get("event") == "trial_triggered_write"]
    verdict = overall_verdict(results)
    for kind in TRIAL_KINDS:
        verdict["trialMatrixCaptured"][kind] = any(
            item.get("kind") == kind and item.get("triggered") for item in results
        )
    return {
        "product": configured["product"],
        "mode": configured["mode"],
        "probeVersion": configured.get("probeVersion"),
        "eventsFile": events_path.name,
        "eventsCount": len(events),
        "traceSessionIdHex": session_id,
        "traceIntegrity": integrity,
        "eventIntegrity": {
            "sequentialSeq": [item.get("seq") for item in events] == list(range(1, len(events) + 1)),
            "writeEvents": len(all_write_events),
            "writesIssuedReported": sum(int(item.get("writesIssued", 0)) for item in all_write_events),
            "eachWriteEventReportsExactlyOne": all(item.get("writesIssued") == 1 for item in all_write_events),
            "overlayInstalled": any(item.get("event") == "overlay_installed" for item in events),
        },
        "verdict": verdict,
        "trials": results,
    }


def print_summary(report: dict[str, Any]) -> None:
    print(f"events: {report['eventsCount']}  trace records: {report['traceIntegrity']['totalRecords']}")
    print(f"write events: {report['eventIntegrity']['writeEvents']}  writes issued: {report['eventIntegrity']['writesIssuedReported']}")
    print(f"verdict: {report['verdict']['verdict']}")
    for item in report["trials"]:
        line = f"  trial {item['trialId']} {item['kind']}: {item['outcome']}"
        if item.get("writePerformed") and "requestedOffsetFromBaselineDeg" in item:
            line += f" | requested offset {item['requestedOffsetFromBaselineDeg']:+.4f} deg"
            if "launchVsRequestedErrorDeg" in item:
                line += f" | launch-vs-requested {item['launchVsRequestedErrorDeg']:+.4f} deg"
            if "launchVsBaselineErrorDeg" in item:
                line += f" | launch-vs-original {item['launchVsBaselineErrorDeg']:+.4f} deg"
            line += f" | held at release: {item.get('readbackHeldAtRelease')}"
        elif item.get("launchHeadingDeg") is not None:
            line += f" | heading {item['launchHeadingDeg']:+.4f} deg"
        elif "gateDiagnostics" in item:
            gates = item["gateDiagnostics"]
            line += (
                f" | modes {sorted(gates['observedGameModes'])}"
                f" | rising pulls {gates['powerRisingEdgesObserved']}"
                f" | accepted {gates['risingEdgesPassingAllGates']}"
                f" | runtime allows {gates['allowedGameModesAtRuntime']}"
            )
        print(line)
    matrix = report["verdict"]["trialMatrixCaptured"]
    print("matrix: " + "  ".join(f"{kind}={'yes' if matrix[kind] else 'no'}" for kind in TRIAL_KINDS))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("events", type=Path, help="8bp_v5_events_*.jsonl from the v5 session")
    parser.add_argument("--trace-dir", type=Path, help="directory containing the session's trace .bin files")
    parser.add_argument("--json-out", type=Path, help="write the full machine-readable report")
    args = parser.parse_args()
    report = analyze(args.events.resolve(), args.trace_dir.resolve() if args.trace_dir else None)
    print_summary(report)
    if args.json_out:
        args.json_out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"report: {args.json_out}")


if __name__ == "__main__":
    main()
