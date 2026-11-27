#!/usr/bin/env python3
"""Observe or recover completed-warning Sonarr imports that become eligible late.

The worker only considers completed Sonarr queue warnings. It waits for the
InfiniDysk/NZBDAV output directory to remain stable, asks Sonarr for its normal
manual-import preview, and submits only candidates with no rejection reasons
when automatic import is explicitly enabled.
"""

import json
import logging
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from collections import defaultdict
from pathlib import Path

SONARR_URL = os.getenv("SONARR_URL", "http://sonarr:8989").rstrip("/")
CONFIG_XML = Path(os.getenv("SONARR_CONFIG_XML", "/sonarr-config/config.xml"))
DOWNLOAD_ROOT = Path(os.getenv("DOWNLOAD_ROOT", "/downloads"))
STATE_PATH = Path(os.getenv("STATE_PATH", "/state/state.json"))
INTERVAL_SECONDS = int(os.getenv("INTERVAL_SECONDS", "180"))
SETTLE_SECONDS = int(os.getenv("SETTLE_SECONDS", "180"))
MAX_DOWNLOADS_PER_RUN = int(os.getenv("MAX_DOWNLOADS_PER_RUN", "3"))
AUTO_IMPORT = os.getenv("AUTO_IMPORT", "false").lower() == "true"
CLEAR_VERIFIED_QUEUE = os.getenv("CLEAR_VERIFIED_QUEUE", "false").lower() == "true"
COMMAND_TIMEOUT_SECONDS = int(os.getenv("COMMAND_TIMEOUT_SECONDS", "180"))

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s",
    stream=sys.stdout,
)
LOG = logging.getLogger("sonarr-import-retry")


def api_key() -> str:
    try:
        key = ET.parse(CONFIG_XML).findtext("ApiKey")
    except (ET.ParseError, OSError) as exc:
        raise RuntimeError(f"cannot read Sonarr API key config: {exc}") from exc
    if not key:
        raise RuntimeError("Sonarr API key is absent from config.xml")
    return key.strip()


def api_request(method: str, path: str, *, query=None, payload=None):
    url = f"{SONARR_URL}{path}"
    if query:
        url += "?" + urllib.parse.urlencode(query, doseq=True)
    body = None
    headers = {"X-Api-Key": api_key(), "Accept": "application/json"}
    if payload is not None:
        body = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    request = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            raw = response.read()
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", "replace")[:500]
        raise RuntimeError(f"{method} {path} failed: HTTP {exc.code}: {detail}") from exc
    except urllib.error.URLError as exc:
        raise RuntimeError(f"{method} {path} failed: {exc.reason}") from exc
    return json.loads(raw) if raw else None


def load_state() -> dict:
    try:
        return json.loads(STATE_PATH.read_text())
    except (OSError, json.JSONDecodeError):
        return {"folders": {}}


def save_state(state: dict) -> None:
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    temporary = STATE_PATH.with_suffix(".tmp")
    temporary.write_text(json.dumps(state, sort_keys=True, indent=2) + "\n")
    temporary.replace(STATE_PATH)


def queue_path_to_local(output_path: str) -> Path | None:
    if not output_path.startswith("/downloads/"):
        return None
    relative = output_path.removeprefix("/downloads/")
    candidate = (DOWNLOAD_ROOT / relative).resolve()
    root = DOWNLOAD_ROOT.resolve()
    if root not in candidate.parents and candidate != root:
        return None
    return candidate


def folder_signature(folder: Path) -> tuple[int, int, int]:
    count = total_size = newest_mtime_ns = 0
    for path in folder.rglob("*"):
        if not path.is_file():
            continue
        stat = path.stat()
        count += 1
        total_size += stat.st_size
        newest_mtime_ns = max(newest_mtime_ns, stat.st_mtime_ns)
    return count, total_size, newest_mtime_ns


def stable_folder(download_id: str, folder: Path, state: dict, now: float) -> bool:
    signature = folder_signature(folder)
    folders = state.setdefault("folders", {})
    previous = folders.get(download_id)
    if not previous or previous.get("signature") != list(signature):
        folders[download_id] = {"signature": list(signature), "stable_since": now}
        LOG.info("waiting for output folder to settle: %s (%d files)", folder.name, signature[0])
        return False
    return now - float(previous["stable_since"]) >= SETTLE_SECONDS


def queue_groups():
    response = api_request("GET", "/api/v3/queue", query={"page": 1, "pageSize": 1000})
    groups = defaultdict(list)
    for row in response.get("records", []):
        if row.get("status") != "completed" or row.get("trackedDownloadStatus") != "warning":
            continue
        if not row.get("downloadId") or not row.get("outputPath"):
            continue
        groups[row["downloadId"]].append(row)
    return groups


def import_preview(download_id: str, output_path: str):
    return api_request(
        "GET",
        "/api/v3/manualimport",
        query={"folder": output_path, "downloadId": download_id, "filterExistingFiles": "true"},
    )


def command_file(candidate: dict) -> dict:
    series = candidate.get("series") or {}
    episodes = candidate.get("episodes") or []
    return {
        "path": candidate["path"],
        "seriesId": series["id"],
        "seasonNumber": candidate.get("seasonNumber"),
        "episodeIds": [episode["id"] for episode in episodes],
        "quality": candidate.get("quality"),
        "languages": candidate.get("languages") or [],
        "releaseGroup": candidate.get("releaseGroup"),
        "indexerFlags": candidate.get("indexerFlags", 0),
        "releaseType": candidate.get("releaseType"),
        # Completed-warning entries can retain stale tracked-download state.
        # Importing without downloadId avoids that cleanup path.
    }


def wait_for_command(command_id: int) -> dict:
    deadline = time.monotonic() + COMMAND_TIMEOUT_SECONDS
    while time.monotonic() < deadline:
        command = api_request("GET", f"/api/v3/command/{command_id}")
        if command.get("status") in {"completed", "failed", "aborted"}:
            return command
        time.sleep(3)
    raise RuntimeError(f"Sonarr command {command_id} did not finish within timeout")


def episode_has_file(episode_id: int) -> bool:
    episode = api_request("GET", f"/api/v3/episode/{episode_id}")
    return bool(episode.get("episodeFileId"))


def clear_verified_rows(rows: list[dict], verified_episode_ids: set[int]) -> None:
    if not CLEAR_VERIFIED_QUEUE:
        return
    for row in rows:
        if row.get("episodeId") not in verified_episode_ids:
            continue
        api_request(
            "DELETE",
            f"/api/v3/queue/{row['id']}",
            query={"removeFromClient": "false", "blocklist": "false"},
        )


def process_group(download_id: str, rows: list[dict], state: dict, now: float) -> bool:
    output_path = rows[0]["outputPath"]
    local_folder = queue_path_to_local(output_path)
    title = rows[0].get("title", download_id)
    if local_folder is None or not local_folder.is_dir():
        LOG.info("skipping %s: completed folder is absent", title)
        return False
    if not stable_folder(download_id, local_folder, state, now):
        return False

    preview = import_preview(download_id, output_path)
    candidates = [candidate for candidate in preview if not candidate.get("rejections")]
    if not candidates:
        LOG.info("skipping %s: no currently eligible Sonarr import candidates", title)
        return False

    LOG.info("eligible import: %s (%d files)", title, len(candidates))
    if not AUTO_IMPORT:
        return True

    command = api_request(
        "POST",
        "/api/v3/command",
        payload={"name": "ManualImport", "importMode": "auto", "files": [command_file(c) for c in candidates]},
    )
    result = wait_for_command(command["id"])
    candidate_episode_ids = {
        episode["id"] for candidate in candidates for episode in (candidate.get("episodes") or [])
    }
    verified = {episode_id for episode_id in candidate_episode_ids if episode_has_file(episode_id)}
    if not verified:
        raise RuntimeError(f"Sonarr command {command['id']} finished {result.get('status')} but no episode files verified")

    clear_verified_rows(rows, verified)
    LOG.info(
        "recovered %s: command=%s status=%s verified_episodes=%d/%d",
        title,
        command["id"],
        result.get("status"),
        len(verified),
        len(candidate_episode_ids),
    )
    return True


def run_once() -> None:
    state = load_state()
    now = time.time()
    groups = queue_groups()
    processed = 0
    LOG.info("completed-warning downloads found: %d", len(groups))
    for download_id, rows in groups.items():
        if processed >= MAX_DOWNLOADS_PER_RUN:
            break
        try:
            acted = process_group(download_id, rows, state, now)
            processed += int(acted)
        except Exception as exc:
            LOG.exception("recovery check failed for %s: %s", rows[0].get("title", download_id), exc)
    save_state(state)


def main() -> None:
    LOG.info(
        "starting; interval=%ss settle=%ss max_downloads=%s auto_import=%s clear_verified_queue=%s",
        INTERVAL_SECONDS,
        SETTLE_SECONDS,
        MAX_DOWNLOADS_PER_RUN,
        AUTO_IMPORT,
        CLEAR_VERIFIED_QUEUE,
    )
    while True:
        try:
            run_once()
        except Exception as exc:
            LOG.exception("run failed: %s", exc)
        time.sleep(INTERVAL_SECONDS)


if __name__ == "__main__":
    main()
