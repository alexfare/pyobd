"""Issue-based Smart Scan templates."""

import json
from pathlib import Path


class SmartScanCatalog:
    def __init__(self, path=None):
        self.path = Path(path) if path else (
            Path(__file__).resolve().parent.parent / "resources" / "smart_scan_templates.json"
        )
        self._templates = self._load()

    @property
    def templates(self):
        return [dict(item) for item in self._templates]

    def template(self, template_id):
        return next(
            (item for item in self._templates if item.get("id") == template_id),
            self._templates[0],
        )

    def _load(self):
        try:
            payload = json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            payload = []
        templates = []
        for item in payload if isinstance(payload, list) else []:
            if not isinstance(item, dict) or not item.get("id") or not item.get("name"):
                continue
            pids = [
                pid for pid in item.get("pids", [])
                if isinstance(pid, dict) and pid.get("pid")
            ]
            templates.append(dict(item, pids=pids))
        if not templates:
            raise ValueError("Smart Scan templates are unavailable")
        return templates
