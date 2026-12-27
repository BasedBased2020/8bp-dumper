#!/usr/bin/env python3
"""Check v6 aim-control evidence against the raw 60 Hz trace.

For every armed shot this reports whether a store was issued, what offset the
trace and event log support, whether the written float survived to release,
and where the cue ball actually launched. An event saying the write succeeded
is never sufficient: the raw trace record and cue velocity must agree.
"""
from __future__ import annotations

import argparse
import ctypes
import json
import math
from pathlib import Path
from typing import Any

from analyze_probe_trace import Record, read_header
from analyze_v5_experiment import (
    diagnose_armed_window,
    finite_number,
    normalize_rad,
    read_events,
    signed_delta_deg,
    signed_delta_rad,
)


PRODUCT = "EightBallDynamicProbe-v6"
EVENT_PREFIX = "8bp_v6_events_"
TRACE_PREFIX = "8bp_trace_"
PROBE_VERSION = "6.0.0"
EVENT_SCHEMA = 2
MODE = "aim_control_configurable_offset"
ALLOWED_MODES = (5, 7)
READBACK_MATCH_RAD = 1.0e-4
LAUNCH_MATCH_DEG = 1.0
# A small offset must beat the untouched baseline by a clear margin before the
# launch is evidence for the write. Without this, 0 deg and sub-degree offsets
# would be labelled as authority merely because both angles are "close".
DISTINGUISH_MARGIN_DEG = 0.25
LAUNCH_SPEED_THRESHOLD = 0.5


def offset_is_valid(value: Any) -> bool:
    return (
        finite_number(value)
        and -180.0 <= float(value) <= 180.0
        and float(value) == math.trunc(float(value))
    )


def validate_configuration(events: list[dict[str, Any]]) -> tuple[dict[str, Any], list[str]]:
    errors: list[str] = []
    configs = [event for event in events if event.get("event") == "session_configured"]
    if len(configs) != 1:
        raise ValueError(f"expected one session_configured event, found {len(configs)}")
    config = configs[0]
    expected = {
        "product": PRODUCT,
        "probeVersion": PROBE_VERSION,
        "eventSchema": EVENT_SCHEMA,
        "mode": MODE,
        "traceMagic": "8BPTRC04",
        "traceFormatVersion": 1,
        "traceRecordBytes": ctypes.sizeof(Record),
        "targetField": "VisualGuide.guideAimAngle",
        "targetFieldOffset": "0x28",
        "allowedGameModes": list(ALLOWED_MODES),
        "maxWritesPerTrial": 1,
        "maxWritesPerArm": 1,
        "maxWritesPerShot": 1,
    }
    for key, wanted in expected.items():
        if config.get(key) != wanted:
            errors.append(f"session_configured.{key}: got {config.get(key)!r}, expected {wanted!r}")
    for key, wanted in (("minOffsetDeg", -180), ("maxOffsetDeg", 180), ("offsetStepDeg", 1), ("defaultOffsetDeg", 0)):
        if not finite_number(config.get(key)) or float(config[key]) != float(wanted):
            errors.append(f"session_configured.{key}: got {config.get(key)!r}, expected {wanted}")
    for key in ("defaultMasterEnabled", "defaultAimTestEnabled", "defaultDryRun"):
        if config.get(key) is not False:
            errors.append(f"session_configured.{key} is not false")
    return config, errors


def read_trace(
    directory: Path, trace_prefix: str, expected_session: str
) -> tuple[dict[int, dict[str, Any]], dict[str, Any]]:
    paths = sorted(directory.glob(trace_prefix + "*.bin"))
    if not paths:
        raise ValueError(f"{directory}: no traces matching {trace_prefix}*.bin")
    wanted: dict[int, dict[str, Any]] = {}
    files: list[dict[str, Any]] = []
    all_modes: dict[str, int] = {}
    record_bytes = ctypes.sizeof(Record)
    previous_sample: int | None = None
    previous_mono: int | None = None
    total = gaps = reversals = 0
    first_sample = last_sample = None
    first_mono = last_mono = None
    for path in paths:
        header, offset = read_header(path)
        if header["sessionId"] != expected_session:
            raise ValueError(f"{path}: session {header['sessionId']} != event log {expected_session}")
        payload = path.stat().st_size - offset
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
                if sample_no in wanted:
                    raise ValueError(f"{path}: duplicate sample number {sample_no}")
                cue = None
                cue_count = min(int(record.sampledBalls), 16)
                for index in range(cue_count):
                    ball = record.balls[index]
                    if int(ball.number) != 0 or int(ball.state) not in (1, 2):
                        continue
                    speed = math.hypot(ball.velocityX, ball.velocityY)
                    if speed > LAUNCH_SPEED_THRESHOLD and (cue is None or speed > cue["speed"]):
                        cue = {
                            "speed": speed,
                            "vx": float(ball.velocityX),
                            "vy": float(ball.velocityY),
                            "positionX": float(ball.positionX),
                            "positionY": float(ball.positionY),
                        }
                game_mode = int(record.game.gameMode)
                mode_key = str(game_mode)
                all_modes[mode_key] = all_modes.get(mode_key, 0) + 1
                wanted[sample_no] = {
                    "mono": mono,
                    "wall": int(record.wallclockNs),
                    "guide": float(record.guideAimAngle),
                    "powerMode": bool(record.cue.powerMode != 0.0),
                    "power": float(record.cue.power),
                    "gameMode": game_mode,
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
    summary = {
        "files": files,
        "totalRecords": total,
        "firstSample": first_sample,
        "lastSample": last_sample,
        "sampleNumberGaps": gaps,
        "nonIncreasingMonotonicSteps": reversals,
        "elapsedSeconds": (last_mono - first_mono) / 1e9 if first_mono is not None else None,
        "observedGameModesAllSamples": all_modes,
    }
    return wanted, summary


EVENT_KEYS = {
    "trial_triggered_write": "trigger",
    "trial_triggered_control": "trigger",
    "release_observed": "release",
    "motion_observed": "motion",
    "trial_ended_no_launch": "endedNoLaunch",
    "trial_cancelled": "cancelled",
    "trial_aborted": "aborted",
}


def collect_trials(events: list[dict[str, Any]]) -> tuple[list[dict[str, Any]], list[str]]:
    trials: dict[int, dict[str, Any]] = {}
    errors: list[str] = []
    for event in events:
        name = event.get("event")
        if name == "trial_armed":
            trial_id = event.get("trialId")
            if not isinstance(trial_id, int) or isinstance(trial_id, bool):
                errors.append("trial_armed has no integer trialId")
                continue
            if trial_id in trials:
                errors.append(f"trial {trial_id}: duplicate trial_armed")
                continue
            trials[trial_id] = {
                "trialId": trial_id,
                "armed": event,
                "trigger": None,
                "release": None,
                "motion": None,
                "endedNoLaunch": None,
                "cancelled": None,
                "aborted": None,
            }
            continue
        key = EVENT_KEYS.get(str(name))
        if key is None:
            continue
        trial_id = event.get("trialId")
        if not isinstance(trial_id, int) or isinstance(trial_id, bool) or trial_id not in trials:
            errors.append(f"event {name} references unknown trial {trial_id!r}")
            continue
        if trials[trial_id][key] is not None:
            errors.append(f"trial {trial_id}: duplicate {key} event")
            continue
        trials[trial_id][key] = event
    return [trials[key] for key in sorted(trials)], errors


def analyze_trial(
    trial: dict[str, Any], trace: dict[int, dict[str, Any]], allowed_modes: tuple[int, ...]
) -> dict[str, Any]:
    armed = trial["armed"]
    trigger = trial["trigger"]
    result: dict[str, Any] = {
        "trialId": trial["trialId"],
        "kind": armed.get("kind"),
        "offsetDeg": armed.get("offsetDeg"),
        "triggered": trigger is not None,
        "writePerformed": bool(trigger and trigger.get("event") == "trial_triggered_write"),
    }
    if trigger is None:
        if trial["aborted"] is not None:
            result["outcome"] = "aborted_invalid_angle"
        elif trial["cancelled"] is not None:
            result["outcome"] = "cancelled_before_trigger"
        else:
            result["outcome"] = "armed_not_triggered"
            result["gateDiagnostics"] = diagnose_armed_window(trial, trace, allowed_modes)
        return result

    is_write = trigger["event"] == "trial_triggered_write"
    wanted_kind = "write_offset" if is_write else "control"
    result["kindMatchesTriggerEvent"] = (
        armed.get("kind") == wanted_kind and trigger.get("kind") == wanted_kind
    )
    result["kind"] = "write_offset" if is_write else "control"
    trigger_sample = trigger.get("sampleNo")
    if not isinstance(trigger_sample, int) or isinstance(trigger_sample, bool):
        result["outcome"] = "trace_missing_trigger"
        return result
    record = trace.get(trigger_sample)
    if record is None:
        result["outcome"] = "trace_missing_trigger"
        return result
    previous = trace.get(trigger_sample - 1)
    game_mode = int(record["gameMode"])
    local_player = record["player"] != 0 and record["lastPlayer"] == record["player"]
    cue_pointer = 0x100000000 <= record["cueAddress"] < 0x0001000000000000 and (record["cueAddress"] & 7) == 0
    guide_pointer = 0x100000000 <= record["guideAddress"] < 0x0001000000000000 and (record["guideAddress"] & 7) == 0
    gates = {
        "gameModeAccepted": game_mode in allowed_modes,
        "localPlayerMatches": local_player,
        "enteredPlayerTurn": record["entered"],
        "cueAddressPlausible": cue_pointer,
        "guideAddressPlausible": guide_pointer,
        "powerModeActive": record["powerMode"],
    }
    rising = bool(previous is not None and record["powerMode"] and not previous["powerMode"])
    result.update({
        "triggerSample": trigger_sample,
        "triggerGameMode": game_mode,
        "triggerLocalPlayer": local_player,
        "triggerEnteredPlayerTurn": record["entered"],
        "triggerPowerMode": record["powerMode"],
        "triggerGates": gates,
        "triggerGatePassed": all(gates.values()),
        "triggerPowerRisingEdgeVerified": rising,
        "rawGuideAtTriggerRad": record["guide"],
    })
    baseline_raw = trigger.get("baselineAimRawRad")
    baseline = trigger.get("baselineAimNormalizedRad")
    if not finite_number(baseline_raw) or not finite_number(baseline):
        result["outcome"] = "missing_baseline_in_event"
        return result
    baseline_raw = float(baseline_raw)
    baseline = float(baseline)
    result["baselineRad"] = baseline
    result["baselineRawRad"] = baseline_raw
    result["baselineNormalizedMatchesRaw"] = abs(signed_delta_rad(normalize_rad(baseline_raw), baseline)) < 1.0e-9
    if previous is not None:
        result["previousSampleMatchesBaseline"] = (
            abs(signed_delta_rad(normalize_rad(previous["guide"]), baseline)) <= READBACK_MATCH_RAD
        )
    raw_trigger_normalized = normalize_rad(record["guide"])
    offset = armed.get("offsetDeg", trigger.get("offsetDeg"))
    result["offsetDeg"] = offset
    requested = trigger.get("requestedAimRad")
    if is_write:
        result["requestedRad"] = requested
        result["requestedOffsetFromBaselineDeg"] = (
            signed_delta_deg(baseline, float(requested)) if finite_number(requested) else None
        )
        result["eventPreWriteRad"] = trigger.get("preWriteReadbackRad")
        result["eventRequestedRad"] = requested
        if finite_number(requested) and offset_is_valid(offset):
            expected = normalize_rad(baseline_raw + math.radians(float(offset)))
            reported_delta = signed_delta_deg(baseline, float(requested))
            # atan2-based signed deltas cannot distinguish +180 from -180; both
            # select the same opposite heading and both sliders are valid.
            delta_error = (reported_delta - float(offset) + 180.0) % 360.0 - 180.0
            result["expectedRequestedRad"] = expected
            result["requestedMatchesOffset"] = (
                abs(signed_delta_rad(expected, float(requested))) <= READBACK_MATCH_RAD
                and abs(delta_error) <= 1.0e-4
            )
            result["rawAtTriggerErrorToRequestedRad"] = signed_delta_rad(float(requested), raw_trigger_normalized)
            result["rawAtTriggerMatchesRequested"] = abs(result["rawAtTriggerErrorToRequestedRad"]) <= READBACK_MATCH_RAD
            result["rawAtTriggerMatchesEventPostWrite"] = (
                finite_number(trigger.get("postWriteReadbackRad"))
                and abs(signed_delta_rad(float(trigger["postWriteReadbackRad"]), raw_trigger_normalized)) <= READBACK_MATCH_RAD
            )
        else:
            result["requestedMatchesOffset"] = False
            result["rawAtTriggerMatchesRequested"] = False
    else:
        result["rawAtTriggerMatchesBaseline"] = abs(signed_delta_rad(baseline, raw_trigger_normalized)) <= READBACK_MATCH_RAD
        result["eventReportedNoWrite"] = trigger.get("writePerformed") is False

    release_event = trial["release"]
    if release_event is None:
        result["outcome"] = "trigger_only_no_release_event"
        return result
    release_sample = release_event.get("releaseSample")
    if not isinstance(release_sample, int) or isinstance(release_sample, bool) or release_sample < trigger_sample:
        result["outcome"] = "invalid_release_sample"
        return result
    result["releaseSample"] = release_sample
    result["samplesFromTriggerToRelease"] = release_sample - trigger_sample
    release_record = trace.get(release_sample)
    missing = [number for number in range(trigger_sample, release_sample + 1) if number not in trace]
    result["traceHasContinuousPullSamples"] = not missing
    result["missingPullSamples"] = len(missing)
    if not missing:
        result["traceSamplesInPull"] = release_sample - trigger_sample + 1
    if is_write and finite_number(requested) and not missing:
        requested_f = float(requested)
        held = [
            abs(signed_delta_rad(requested_f, normalize_rad(trace[number]["guide"]))) < READBACK_MATCH_RAD
            for number in range(trigger_sample, release_sample + 1)
        ]
        result["readbackHeldCountInPull"] = sum(held)
        result["readbackMatchedEveryPullSample"] = all(held)
        result["readbackHeldAtRelease"] = held[-1]
        if release_record is not None:
            result["aimAtReleaseRawRad"] = release_record["guide"]
            result["aimAtReleaseNormalizedRad"] = normalize_rad(release_record["guide"])
            result["traceAtReleaseMatchesEventAim"] = (
                finite_number(release_event.get("aimAtReleaseNormalizedRad"))
                and abs(signed_delta_rad(float(release_event["aimAtReleaseNormalizedRad"]),
                                         result["aimAtReleaseNormalizedRad"])) <= READBACK_MATCH_RAD
            )
    elif not is_write and not missing:
        held = [
            abs(signed_delta_rad(baseline, normalize_rad(trace[number]["guide"]))) <= READBACK_MATCH_RAD
            for number in range(trigger_sample, release_sample + 1)
        ]
        result["readbackMatchedBaselineEveryPullSample"] = all(held)
        if release_record is not None:
            result["aimAtReleaseRawRad"] = release_record["guide"]
            result["aimAtReleaseNormalizedRad"] = normalize_rad(release_record["guide"])

    motion = trial["motion"]
    if motion is None:
        result["outcome"] = "released_no_motion" if trial["endedNoLaunch"] is not None else "released_waiting_for_motion"
        return result
    launch_sample = motion.get("launchSample")
    if not isinstance(launch_sample, int) or isinstance(launch_sample, bool) or launch_sample < release_sample:
        result["outcome"] = "invalid_launch_sample"
        return result
    launch_record = trace.get(launch_sample)
    if launch_record is None or launch_record["cue"] is None:
        result["outcome"] = "launch_sample_unreadable"
        return result
    cue = launch_record["cue"]
    heading = math.atan2(cue["vy"], cue["vx"])
    result.update({
        "launchSample": launch_sample,
        "launchSpeed": cue["speed"],
        "launchVelocityX": cue["vx"],
        "launchVelocityY": cue["vy"],
        "launchHeadingRad": heading,
        "launchHeadingDeg": math.degrees(heading),
        "launchHeadingNormalizedRad": normalize_rad(heading),
    })
    earlier_motion = [
        number for number in range(release_sample, launch_sample) if trace.get(number, {}).get("cue") is not None
    ]
    result["earlierMotionSamplesAtOrAfterRelease"] = len(earlier_motion)
    result["launchIsFirstTraceMotion"] = not earlier_motion
    result["launchVsBaselineErrorDeg"] = signed_delta_deg(baseline, heading)
    speed_agrees = (
        finite_number(motion.get("cueLaunchSpeed"))
        and abs(float(motion["cueLaunchSpeed"]) - cue["speed"]) <= max(1.0e-4, cue["speed"] * 1.0e-6)
    )
    velocity_agrees = all(
        finite_number(motion.get(key)) and abs(float(motion[key]) - cue[axis]) <= max(1.0e-4, abs(cue[axis]) * 1.0e-6)
        for key, axis in (("cueLaunchVelocityX", "vx"), ("cueLaunchVelocityY", "vy"))
    )
    result["launchTraceAgreesWithEvent"] = speed_agrees and velocity_agrees
    if is_write and finite_number(requested):
        requested_f = float(requested)
        error_requested = signed_delta_deg(requested_f, heading)
        error_baseline = result["launchVsBaselineErrorDeg"]
        held_at_launch = abs(signed_delta_rad(requested_f, normalize_rad(launch_record["guide"]))) < READBACK_MATCH_RAD
        closer_to_requested = abs(error_requested) + DISTINGUISH_MARGIN_DEG < abs(error_baseline)
        closer_to_baseline = abs(error_baseline) + DISTINGUISH_MARGIN_DEG < abs(error_requested)
        result.update({
            "launchVsRequestedErrorDeg": error_requested,
            "launchMatchesRequested": abs(error_requested) <= LAUNCH_MATCH_DEG,
            "launchMatchesBaseline": abs(error_baseline) <= LAUNCH_MATCH_DEG,
            "launchCloserToRequested": closer_to_requested,
            "launchCloserToBaseline": closer_to_baseline,
            "readbackHeldAtLaunch": held_at_launch,
        })
        if finite_number(motion.get("launchVsRequestedErrorDeg")):
            result["eventLaunchErrorAgreesDeg"] = abs(float(motion["launchVsRequestedErrorDeg"]) - error_requested) <= 1e-3
        prerequisites = (
            result.get("kindMatchesTriggerEvent", False)
            and result["triggerGatePassed"]
            and rising
            and result.get("baselineNormalizedMatchesRaw", False)
            and result.get("requestedMatchesOffset", False)
            and result.get("rawAtTriggerMatchesRequested", False)
            and result.get("traceHasContinuousPullSamples", False)
            and result.get("launchIsFirstTraceMotion", False)
            and result.get("launchTraceAgreesWithEvent", False)
        )
        if not prerequisites:
            result["outcome"] = "write_prerequisites_not_met"
        elif not result.get("readbackMatchedEveryPullSample", False):
            if not result.get("readbackHeldAtRelease", False):
                result["outcome"] = "readback_reverted_before_release"
            else:
                result["outcome"] = "readback_not_held_every_pull_sample"
        elif not held_at_launch:
            result["outcome"] = "readback_changed_at_launch"
        elif result["launchMatchesRequested"] and closer_to_requested:
            result["outcome"] = "authority_confirmed"
        elif result["launchMatchesBaseline"] and closer_to_baseline:
            result["outcome"] = "launch_followed_baseline_not_write"
        elif result["launchMatchesRequested"] and result["launchMatchesBaseline"]:
            result["outcome"] = "heading_not_discriminating"
        else:
            result["outcome"] = "held_but_launch_mismatch"
        return result
    if is_write:
        result["outcome"] = "invalid_requested_angle"
        return result

    error_baseline = result["launchVsBaselineErrorDeg"]
    result["controlLaunchMatchesBaseline"] = abs(error_baseline) <= LAUNCH_MATCH_DEG
    prerequisites = (
        result.get("kindMatchesTriggerEvent", False)
        and result["triggerGatePassed"]
        and rising
        and result.get("rawAtTriggerMatchesBaseline", False)
        and result.get("eventReportedNoWrite", False)
        and result.get("traceHasContinuousPullSamples", False)
        and result.get("launchIsFirstTraceMotion", False)
        and result.get("launchTraceAgreesWithEvent", False)
    )
    if not prerequisites:
        result["outcome"] = "control_prerequisites_not_met"
    elif result["controlLaunchMatchesBaseline"]:
        result["outcome"] = "control_baseline_matched"
    else:
        result["outcome"] = "control_heading_changed_without_write"
    return result


def analyze(events_path: Path, trace_dir: Path | None = None) -> dict[str, Any]:
    events = read_events(events_path)
    config, contract_errors = validate_configuration(events)
    session_hex = config.get("sessionIdHex")
    if not isinstance(session_hex, str) or len(session_hex) != 16:
        raise ValueError("session_configured has no 16-digit sessionIdHex")
    try:
        int(session_hex, 16)
    except ValueError as error:
        raise ValueError("session_configured sessionIdHex is not hexadecimal") from error
    errors: list[str] = list(contract_errors)
    seqs = [event.get("seq") for event in events]
    sequential = seqs == list(range(1, len(events) + 1))
    if not sequential:
        errors.append("event seq is not exactly 1..N")
    for index, event in enumerate(events, 1):
        if event.get("product") != PRODUCT:
            errors.append(f"event {index}: unexpected product {event.get('product')!r}")
        if event.get("sessionIdHex") != session_hex:
            errors.append(f"event {index}: session mismatch")
    write_events = [event for event in events if event.get("event") == "trial_triggered_write"]
    writes_issued = 0
    each_one = True
    for event in write_events:
        issued = event.get("writesIssued")
        if issued != 1 or isinstance(issued, bool) or event.get("writePerformed") is not True:
            each_one = False
        if isinstance(issued, int) and not isinstance(issued, bool):
            writes_issued += issued
    if not each_one:
        errors.append("a triggered-write event does not report exactly one store")
    write_event_ids = [event.get("trialId") for event in write_events]
    if len(set(write_event_ids)) != len(write_event_ids):
        errors.append("more than one write event for a trial")
    for event in events:
        if event.get("event") == "trial_triggered_control" and event.get("writePerformed") is not False:
            errors.append("control trigger does not report writePerformed=false")
        if event.get("event") == "trial_aborted" and event.get("writePerformed") is not False:
            errors.append("aborted trial does not report writePerformed=false")
    trials, trial_errors = collect_trials(events)
    errors.extend(trial_errors)
    for trial in trials:
        armed = trial["armed"]
        if armed.get("kind") == "write_offset":
            if not offset_is_valid(armed.get("offsetDeg")):
                errors.append(f"trial {trial['trialId']}: armed write offset is not an integer in [-180,180]")
            if armed.get("writeIntent") is not True:
                errors.append(f"trial {trial['trialId']}: write_offset armed without writeIntent")
        elif armed.get("kind") == "control":
            if armed.get("offsetDeg") != 0 or armed.get("writeIntent") is not False:
                errors.append(f"trial {trial['trialId']}: control arm has non-zero offset or write intent")
        else:
            errors.append(f"trial {trial['trialId']}: unknown armed kind {armed.get('kind')!r}")

    if trace_dir is None:
        trace_dir = events_path.parent
    name = events_path.name
    if not name.startswith(EVENT_PREFIX) or not name.endswith(".jsonl"):
        raise ValueError(f"{events_path}: expected {EVENT_PREFIX}*.jsonl")
    stamp = name[len(EVENT_PREFIX):-len(".jsonl")]
    trace_prefix = TRACE_PREFIX + stamp + "_"
    raw_trace, trace_summary = read_trace(trace_dir.resolve(), trace_prefix, session_hex)
    analyzed = [analyze_trial(trial, raw_trace, ALLOWED_MODES) for trial in trials]
    if trace_summary["sampleNumberGaps"] != 0 or trace_summary["nonIncreasingMonotonicSteps"] != 0:
        errors.append("trace sample number or monotonic clock integrity failure")
    if trace_summary["firstSample"] != 1:
        errors.append("trace does not start at sample 1")
    if trace_summary["totalRecords"] != len(raw_trace):
        errors.append("trace has duplicate sample numbers")
    if config.get("allowedGameModes") != list(ALLOWED_MODES):
        errors.append("runtime mode allowlist is not [5,7]")

    write_results = [item for item in analyzed if item["kind"] == "write_offset" and item["triggered"]]
    control_results = [item for item in analyzed if item["kind"] == "control" and item["triggered"]]
    authority = [item for item in write_results if item["outcome"] == "authority_confirmed"]
    launched_outcomes = {
        "authority_confirmed",
        "launch_followed_baseline_not_write",
        "heading_not_discriminating",
        "held_but_launch_mismatch",
        "readback_reverted_before_release",
        "readback_not_held_every_pull_sample",
        "readback_changed_at_launch",
    }
    completed = [item for item in write_results if item["outcome"] in launched_outcomes]
    without_launch = [item for item in write_results if item["outcome"] not in launched_outcomes]
    non_authority_launched = [item for item in completed if item["outcome"] != "authority_confirmed"]
    controls_matched = [item for item in control_results if item["outcome"] == "control_baseline_matched"]
    controls_moved = [item for item in control_results if item["outcome"] == "control_heading_changed_without_write"]

    if errors:
        verdict = "invalid_evidence"
    elif authority and not non_authority_launched and not controls_moved:
        verdict = "aim_write_changed_launch_heading"
    elif authority:
        verdict = "mixed_results"
    elif completed and not authority:
        verdict = "aim_write_not_confirmed"
    elif controls_moved:
        verdict = "control_changed_without_write"
    elif write_results:
        verdict = "no_write_launch_evidence"
    else:
        verdict = "no_triggered_write_trials"

    outcomes: dict[str, list[str]] = {}
    for item in analyzed:
        outcomes.setdefault(str(item["kind"]), []).append(str(item["outcome"]))
    return {
        "product": PRODUCT,
        "mode": MODE,
        "probeVersion": PROBE_VERSION,
        "eventSchema": EVENT_SCHEMA,
        "eventsFile": events_path.name,
        "eventsCount": len(events),
        "traceSessionIdHex": session_hex,
        "traceIntegrity": trace_summary,
        "eventIntegrity": {
            "sequentialSeq": sequential,
            "writeEvents": len(write_events),
            "writesIssuedReported": writes_issued,
            "eachWriteEventReportsExactlyOne": each_one,
            "overlayInstalled": any(event.get("event") == "overlay_installed" for event in events),
            "contractErrors": errors,
        },
        "verdict": {
            "verdict": verdict,
            "authorityConfirmedWrites": len(authority),
            "authorityConfirmedOffsetsDeg": [item["offsetDeg"] for item in authority],
            "writeTrialsTriggered": len(write_results),
            "writeTrialsCompleted": len(completed),
            "nonAuthorityLaunchedWrites": len(non_authority_launched),
            "writesWithoutLaunchEvidence": len(without_launch),
            "controlsCapturedMatchingBaseline": len(controls_matched),
            "controlsMovedWithoutWrite": len(controls_moved),
            "outcomesByKind": outcomes,
        },
        "trials": analyzed,
    }


def print_summary(report: dict[str, Any]) -> None:
    print(f"events: {report['eventsCount']}  trace records: {report['traceIntegrity']['totalRecords']}")
    verdict = report["verdict"]
    print(f"write events: {report['eventIntegrity']['writeEvents']}  writes issued: {report['eventIntegrity']['writesIssuedReported']}")
    print(f"verdict: {verdict['verdict']}")
    print(
        f"  authority-confirmed writes: {verdict['authorityConfirmedWrites']} "
        f"offsets: {verdict['authorityConfirmedOffsetsDeg']}  "
        f"completed write launches: {verdict['writeTrialsCompleted']}  "
        f"writes without launch evidence: {verdict['writesWithoutLaunchEvidence']}"
    )
    for item in report["trials"]:
        if item["triggered"] and "launchVsRequestedErrorDeg" in item:
            detail = (
                f"requested offset {item['offsetDeg']:+.4f} deg | "
                f"launch-vs-requested {item['launchVsRequestedErrorDeg']:+.4f} deg | "
                f"launch-vs-original {item['launchVsBaselineErrorDeg']:+.4f} deg | "
                f"held at release: {item.get('readbackHeldAtRelease')}"
            )
        else:
            detail = ""
        print(f"  trial {item['trialId']} {item['kind']}: {item['outcome']} {detail}".rstrip())
    errors = report["eventIntegrity"]["contractErrors"]
    if errors:
        print("integrity errors:")
        for error in errors:
            print(f"  {error}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("events", type=Path, help="8bp_v6_events_*.jsonl from a v6.0.0 session")
    parser.add_argument("--trace-dir", type=Path, help="directory containing the session's trace .bin files")
    parser.add_argument("--json-out", type=Path, help="write the full machine-readable report")
    args = parser.parse_args()
    report = analyze(args.events.resolve(), args.trace_dir.resolve() if args.trace_dir else None)
    print_summary(report)
    if args.json_out:
        args.json_out.write_text(json.dumps(report, indent=2, allow_nan=False) + "\n", encoding="utf-8")
        print(f"report: {args.json_out}")
    if report["verdict"]["verdict"] == "invalid_evidence":
        raise SystemExit(2)


if __name__ == "__main__":
    main()
