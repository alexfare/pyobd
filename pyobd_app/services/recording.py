"""CSV live-data recording independent of the UI framework."""

import csv
import datetime
import json
from math import isfinite
from pathlib import Path
import re
import time
import shutil


class RecordingService:
    def __init__(self, directory=None):
        self.directory = Path(directory) if directory else Path.home() / ".pyobd" / "sessions"
        self._file = None
        self._writer = None
        self._started = None
        self._metadata = None
        self.selected_pids = set()
        self.samples = 0

    @property
    def active(self):
        return self._file is not None

    def start(self, name, selected_pids, vehicle="Unassigned", smart_scan=None):
        self.stop()
        self.directory.mkdir(parents=True, exist_ok=True)
        stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
        safe_name = re.sub(r"[^A-Za-z0-9._-]+", "-", name).strip("-.") or "session"
        csv_path = self.directory / "{}-{}.csv".format(stamp, safe_name)
        self._file = csv_path.open("w", newline="", encoding="utf-8")
        self._writer = csv.writer(self._file)
        self._started = time.monotonic()
        self.selected_pids = set(selected_pids)
        self.samples = 0
        self._metadata = {
            "name": name,
            "file": csv_path.name,
            "started_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
            "ended_at": "",
            "vehicle": vehicle,
            "samples": 0,
            "duration_seconds": 0,
            "metadata_path": csv_path.with_suffix(".json"),
        }
        if smart_scan is not None:
            self._metadata["smart_scan"] = smart_scan
        try:
            self._writer.writerow(["Timestamp", "Elapsed Seconds", "PID", "Sensor", "Value"])
            self._write_metadata()
        except OSError:
            self._file.close()
            self._file = None
            self._writer = None
            self._metadata = None
            self.selected_pids.clear()
            raise
        return csv_path

    def write(self, readings):
        if not self.active:
            return
        previous_samples = self.samples
        scan = self._metadata.get("smart_scan")
        for reading in readings:
            if reading.pid not in self.selected_pids:
                continue
            value = reading.value + ((" " + reading.unit) if reading.unit else "")
            self._writer.writerow([
                datetime.datetime.now().astimezone().isoformat(timespec="milliseconds"),
                "{:.3f}".format(time.monotonic() - self._started),
                reading.pid, reading.label, value,
            ])
            self.samples += 1
            if scan is not None:
                self._summarize_reading(scan["readings"][reading.pid], reading)
        if self.samples // 25 > previous_samples // 25:
            self._file.flush()

    @staticmethod
    def _summarize_reading(row, reading):
        row["samples"] += 1
        try:
            value = float(reading.value.replace(",", ""))
        except (TypeError, ValueError):
            return
        if not isfinite(value):
            return
        if row["numeric_samples"] and row["unit"] != reading.unit:
            return
        row["unit"] = reading.unit
        row["numeric_samples"] += 1
        row["low"] = value if row["low"] is None else min(row["low"], value)
        row["high"] = value if row["high"] is None else max(row["high"], value)
        lower, upper = row["minimum"], row["maximum"]
        if (lower is not None and value < lower) or (upper is not None and value > upper):
            row["outside"] += 1

    def stop(self, interrupted=False):
        if not self.active:
            return None
        duration = max(0.0, time.monotonic() - self._started)
        file = self._file
        self._file = None
        self._writer = None
        try:
            file.close()
            self._metadata.update({
                "ended_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
                "samples": self.samples,
                "duration_seconds": round(duration, 3),
            })
            if "smart_scan" in self._metadata:
                self._metadata["smart_scan"]["interrupted"] = interrupted
            self._write_metadata()
            return dict(self._metadata)
        finally:
            self._metadata = None
            self._started = None
            self.selected_pids.clear()

    def _write_metadata(self):
        path = self._metadata["metadata_path"]
        data = {key: value for key, value in self._metadata.items() if key != "metadata_path"}
        path.write_text(json.dumps(data, indent=2), encoding="utf-8")

    def sessions(self):
        self.directory.mkdir(parents=True, exist_ok=True)
        sessions = []
        for metadata_path in self.directory.glob("*.json"):
            try:
                data = json.loads(metadata_path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            csv_path = self.directory / Path(str(data.get("file", ""))).name
            if not csv_path.is_file():
                continue
            data.update({
                "metadata_path": str(metadata_path),
                "csv_path": str(csv_path),
            })
            sessions.append(data)
        return sorted(
            sessions, key=lambda item: item.get("started_at", ""), reverse=True
        )

    def rename_session(self, csv_path, name):
        session = next(
            (item for item in self.sessions() if item["csv_path"] == csv_path), None
        )
        if session is None:
            return
        session["name"] = name
        metadata_path = Path(session.pop("metadata_path"))
        session.pop("csv_path", None)
        metadata_path.write_text(json.dumps(session, indent=2), encoding="utf-8")

    def delete_session(self, csv_path):
        path = Path(csv_path)
        for target in (path, path.with_suffix(".json")):
            try:
                target.unlink()
            except OSError:
                pass

    @staticmethod
    def export_session(csv_path, destination):
        shutil.copy2(csv_path, destination)

