"""Framework-neutral v3 application information."""

from importlib.metadata import PackageNotFoundError, version
from pathlib import Path
import sys


def _app_version():
    root = Path(getattr(sys, "_MEIPASS", Path(__file__).resolve().parent.parent))
    project_file = root / "pyproject.toml"
    if project_file.is_file():
        try:
            import tomllib
        except ImportError:
            import tomli as tomllib

        with project_file.open("rb") as file:
            project = tomllib.load(file).get("project", {})
        if project.get("name") == "pyobd2":
            return project["version"]

    try:
        return version("pyobd2")
    except PackageNotFoundError:
        return "unknown"


APP_VERSION = _app_version()
PROJECT_URL = "https://github.com/alexfare/pyobd"
RELEASES_URL = PROJECT_URL + "/releases/latest"
RELEASE_API_URL = "https://api.github.com/repos/alexfare/pyobd/releases/latest"
ISSUES_URL = PROJECT_URL + "/issues"
SUPPORT_URL = "https://farebros.com/module.php?module=app_directory&page=support&slug=pyobd"
LICENSE_URL = PROJECT_URL + "/blob/main/COPYING"
ADAPTER_URL = "https://www.google.com/search?q=elm327+obd2+scanner"

