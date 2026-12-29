#!/usr/bin/env python3
"""Expose a local Ollama-compatible inference API over a private Tailnet.

Run this after joining the notebook runtime to Tailscale. The inference backend
stays on loopback; Tailscale Serve provides the private HTTPS entry point.
"""

from __future__ import annotations

import os
import signal
import subprocess
import sys
from typing import Any

try:
    import requests
    from fastapi import FastAPI, HTTPException
    from fastapi.responses import JSONResponse
    import uvicorn
except ImportError as exc:  # pragma: no cover - exercised in notebook setup
    raise SystemExit(
        "Missing bridge dependencies. Install them with: "
        "python -m pip install fastapi uvicorn requests"
    ) from exc


BACKEND_URL = os.environ.get("INFERENCE_URL", "http://127.0.0.1:11434/api/generate")
PORT = int(os.environ.get("BRIDGE_PORT", "8000"))
app = FastAPI(title="Private GPU Inference Bridge", version="1.0")


def command_output(*command: str) -> str | None:
    try:
        result = subprocess.run(command, check=True, capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return None
    return result.stdout.strip()


def gpu_model() -> str:
    name = command_output("nvidia-smi", "--query-gpu=name", "--format=csv,noheader")
    if name:
        return name.splitlines()[0]
    try:
        import torch

        if torch.cuda.is_available():
            return torch.cuda.get_device_name(0)
    except ImportError:
        pass
    return "unavailable"


def tailscale_ip() -> str | None:
    value = command_output("tailscale", "ip", "-4")
    return value.splitlines()[0] if value else None


@app.get("/health")
def health() -> dict[str, Any]:
    ip = tailscale_ip()
    return {
        "status": "ok" if ip else "tailscale_unavailable",
        "gpu_model": gpu_model(),
        "tailscale_ipv4": ip,
        "backend_url": BACKEND_URL,
    }


@app.post("/generate")
def generate(payload: dict[str, Any]) -> JSONResponse:
    """Forward an Ollama /api/generate payload to the local inference backend."""
    try:
        response = requests.post(BACKEND_URL, json=payload, timeout=(5, 600))
        response.raise_for_status()
    except requests.RequestException as exc:
        raise HTTPException(status_code=502, detail=f"Inference backend request failed: {exc}") from exc
    try:
        return JSONResponse(response.json(), status_code=response.status_code)
    except ValueError:
        return JSONResponse({"response": response.text}, status_code=response.status_code)


def start_serve() -> str:
    """Publish the loopback API through Tailscale Serve, never a public tunnel."""
    try:
        result = subprocess.run(
            ["tailscale", "serve", "--bg", f"http://127.0.0.1:{PORT}"],
            check=True,
            capture_output=True,
            text=True,
        )
    except FileNotFoundError as exc:
        raise SystemExit("tailscale CLI was not found; join the Tailnet before starting the bridge") from exc
    except subprocess.CalledProcessError as exc:
        message = exc.stderr.strip() or exc.stdout.strip() or str(exc)
        raise SystemExit(f"Could not configure private Tailscale Serve: {message}") from exc
    return result.stdout.strip()


def stop_serve() -> None:
    # The notebook uses an ephemeral node, so clearing its Serve config is safe.
    subprocess.run(["tailscale", "serve", "reset"], check=False, capture_output=True)
    subprocess.run(["tailscale", "logout"], check=False, capture_output=True)


def main() -> None:
    serve_status = start_serve()
    ip = tailscale_ip()
    print(f"Tailnet IPv4: {ip}" if ip else "Tailnet IPv4 unavailable")
    if serve_status:
        print(serve_status)
    print("Press Ctrl+C to stop the API, clear Serve, and log out the ephemeral node.")

    def shutdown(_signum: int, _frame: Any) -> None:
        raise SystemExit(0)

    signal.signal(signal.SIGINT, shutdown)
    signal.signal(signal.SIGTERM, shutdown)
    try:
        uvicorn.run(app, host="127.0.0.1", port=PORT)
    finally:
        stop_serve()


if __name__ == "__main__":
    main()
