#!/usr/bin/env python3
from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
import time
import webbrowser
from pathlib import Path

ROOT = Path(__file__).resolve().parent
BACKEND = ROOT / "backend"
FRONTEND = ROOT / "frontend"
STATIC = ROOT / "static"
VENV = BACKEND / ".venv"


def run(command: list[str], cwd: Path) -> None:
    print(f"$ {' '.join(command)}")
    subprocess.run(command, cwd=cwd, check=True)


def require_command(name: str) -> None:
    if shutil.which(name) is None:
        raise RuntimeError(f"{name} is required but was not found on PATH")


def require_node_20() -> None:
    require_command("node")
    require_command("npm")

    version = subprocess.check_output(["node", "--version"], text=True).strip()
    match = re.match(r"v(\d+)\.", version)
    major = int(match.group(1)) if match else 0
    if major < 20:
        raise RuntimeError(f"Node.js 20 or newer is required. Current version: {version}")


def python_executable() -> Path:
    if os.name == "nt":
        return VENV / "Scripts" / "python.exe"
    return VENV / "bin" / "python"


def ensure_backend() -> Path:
    if not python_executable().exists():
        run([sys.executable, "-m", "venv", str(VENV)], ROOT)

    python = python_executable()
    run([str(python), "-m", "pip", "install", "-r", "requirements.txt"], BACKEND)
    return python


def ensure_frontend() -> None:
    require_node_20()

    if not (FRONTEND / "node_modules").exists():
        run(["npm", "install"], FRONTEND)

    run(["npm", "run", "build"], FRONTEND)

    dist = FRONTEND / "dist"
    if not dist.exists():
        raise RuntimeError("Frontend build did not create frontend/dist")

    if STATIC.exists():
        shutil.rmtree(STATIC)
    shutil.copytree(dist, STATIC)


def main() -> None:
    python = ensure_backend()
    ensure_frontend()

    url = "http://localhost:8000"
    print(f"Starting SYNTEX at {url}")
    process = subprocess.Popen(
        [str(python), "-m", "uvicorn", "app.main:app", "--host", "127.0.0.1", "--port", "8000"],
        cwd=BACKEND,
    )

    try:
        time.sleep(1.5)
        webbrowser.open(url)
        process.wait()
    except KeyboardInterrupt:
        process.terminate()
        process.wait(timeout=10)


if __name__ == "__main__":
    main()
