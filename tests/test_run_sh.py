"""run.sh must start the app when its regenerable folders were cleaned up.

A disk cleanup deleted `.venv`; run.sh then exited at once and the app could not be opened from the
Constellation until someone ran `make setup` by hand. Stub `uv` and `npm` stand in for the real installers.
"""
import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]

PYTHON_STUB = '#!/bin/sh\nif [ "$1" = -c ]; then exit {probe}; fi\necho "python $*" >> "{log}"\n'
UV_STUB = """#!/bin/sh
echo "uv $*" >> "{log}"
[ "{works}" = yes ] || exit 1
mkdir -p .venv/bin
cp "{good}" .venv/bin/python
"""


@pytest.fixture()
def app(tmp_path):
    """A copy of run.sh in a folder with a space, with its database and built UI already there."""
    root = tmp_path / "The Inkfall Vault"
    for d in ("data", "web/app", "web/out", "web/node_modules/.bin"):
        (root / d).mkdir(parents=True)
    for source in ("web/app/page.tsx", "web/package.json", "web/node_modules/new.js"):
        (root / source).touch()
    os.utime(root / "web/app/page.tsx", (1, 1))
    os.utime(root / "web/package.json", (1, 1))
    (root / "data/inkfall.db").touch()
    (root / "web/out/index.html").touch()
    shutil.copy(ROOT / "run.sh", root / "run.sh")
    (tmp_path / "bin").mkdir()
    return root


def script(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(0o755)


def start(app: Path, uv: str | None) -> tuple[subprocess.CompletedProcess, str]:
    log, good, bin_dir = app.parent / "log", app.parent / "good-python", app.parent / "bin"
    script(good, PYTHON_STUB.format(probe=0, log=log))
    if uv:
        script(bin_dir / "uv", UV_STUB.format(log=log, good=good, works=uv))
    env = {"PATH": f"{bin_dir}:/usr/bin:/bin", "HOME": os.environ["HOME"], "INKFALL_API_PORT": "59999"}
    done = subprocess.run([str(app / "run.sh")], env=env, capture_output=True, text=True, timeout=30, check=False)
    return done, log.read_text() if log.exists() else ""


def test_a_missing_venv_is_rebuilt_from_the_lockfile_and_the_app_starts(app):
    done, log = start(app, uv="yes")
    assert done.returncode == 0, done.stderr
    assert log.splitlines()[0] == "uv sync --frozen --extra dense"
    assert "python -m uvicorn inkfall.api:create_app" in log


def test_a_half_installed_venv_is_repaired(app):
    script(app / ".venv/bin/python", PYTHON_STUB.format(probe=1, log=app.parent / "log"))
    done, log = start(app, uv="yes")
    assert done.returncode == 0, done.stderr
    assert log.startswith("uv sync")


def test_a_working_venv_is_left_alone(app):
    script(app / ".venv/bin/python", PYTHON_STUB.format(probe=0, log=app.parent / "log"))
    done, log = start(app, uv="yes")
    assert done.returncode == 0, done.stderr
    assert "uv sync" not in log


@pytest.mark.parametrize("uv", [None, "no"])
def test_when_it_cannot_be_rebuilt_it_says_what_to_do(app, uv):
    done, log = start(app, uv=uv)
    assert done.returncode == 1
    assert "make setup" in done.stderr
    assert "uvicorn" not in log


@pytest.mark.parametrize(("built", "edited", "rebuilds"), [(100, 200, True), (200, 100, False)])
def test_the_ui_is_rebuilt_only_when_a_source_is_newer_than_the_build(app, built, edited, rebuilds):
    """It was built only when missing, so an updated checkout kept serving the old page."""
    script(app / ".venv/bin/python", PYTHON_STUB.format(probe=0, log=app.parent / "log"))
    script(app / "web/node_modules/.bin/next", f'#!/bin/sh\necho "next $*" >> "{app.parent / "log"}"\n')
    os.utime(app / "web/out/index.html", (built, built))
    os.utime(app / "web/app/page.tsx", (edited, edited))
    done, log = start(app, uv="yes")
    assert done.returncode == 0, done.stderr
    assert ("next build" in log) is rebuilds
