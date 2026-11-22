"""
HTTP contract shared by every classifier runtime. See
../docs/classifier-contract.md. Reachable only on the compose network.
No URLs or bytes are ever logged: kind, decision, score and timing only.
"""

from __future__ import annotations

import logging
import os
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse
from PIL import Image

from ensemble import Backbone, Member, combine
from frames import extract
from lanes import Lanes, Stages

THRESHOLD = float(os.environ.get("THRESHOLD", "0.5"))
MAX_CONCURRENT = int(os.environ.get("MAX_CONCURRENT", "3"))
# Videos (decode and inference) may hold at most this many of the slots, so an
# image always finds one (lanes.py). Default: all but one.
VIDEO_MAX_CONCURRENT = int(os.environ.get("VIDEO_MAX_CONCURRENT", str(max(1, MAX_CONCURRENT - 1))))
WARM_MODEL = os.environ.get("WARM_MODEL", "1").strip().lower() not in {"0", "false", "no"}

log = logging.getLogger("still-classifier")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")


def _int_header(request: Request, name: str):
    v = request.headers.get(name)
    try:
        return int(v) if v is not None else None
    except ValueError:
        return None


def make_app(members: list[Member], backbones: dict[str, Backbone], info: dict) -> FastAPI:
    """`members` read scores from `backbones` and are combined by
    ensemble.combine. `info` is merged into /healthz (model, device, runtime)."""
    # Bound parallel inference so threads don't oversubscribe the CPU/GPU, and keep
    # video (decode included) out of at least one slot so images never queue behind it.
    lanes = Lanes(MAX_CONCURRENT, VIDEO_MAX_CONCURRENT)
    gates: dict = {}

    def video_gate():
        # One per event loop (uvicorn runs one; tests run several), created inside it.
        import asyncio
        loop = asyncio.get_running_loop()
        if loop not in gates:
            gates.clear()
            gates[loop] = asyncio.Semaphore(lanes.video_max)
        return gates[loop]
    model_name = info.get("model", "unknown")
    members_info = [{"name": m.name, "threshold": m.threshold, "views": m.views} for m in members]

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        if WARM_MODEL and backbones:
            import anyio
            probe = Image.new("RGB", (224, 224), (32, 32, 32))

            def run() -> None:
                for backbone in backbones.values():
                    backbone([probe])

            await anyio.to_thread.run_sync(run)
            log.info("model warm-up complete")
        yield

    app = FastAPI(lifespan=lifespan)

    @app.get("/healthz")
    def healthz():
        return {"ok": True, "threshold": THRESHOLD, "members": members_info, **info}

    @app.post("/v1/classify")
    async def classify(request: Request):
        body = await request.body()
        ctype = (request.headers.get("x-content-type") or "").split(";")[0].strip().lower()
        # Later byte range of a progressive MP4: the checkpoint prepends the
        # file's header (X-Header-Length bytes) and says where the range sits.
        hlen = _int_header(request, "x-header-length") or 0
        offset = _int_header(request, "x-range-start")
        total = _int_header(request, "x-total-length")
        started = time.monotonic()
        if not body or hlen >= len(body):
            return JSONResponse({"error": "empty body"}, status_code=400)
        header, media = (body[:hlen], body[hlen:]) if hlen else (b"", body)

        stages = Stages()
        # Same rule as frames.extract: a ranged header, or anything not labelled image/*, is
        # decoded as video. Known before decoding, so a video's ffmpeg work runs in its lane.
        video_hint = bool(hlen) or not ctype.startswith("image/")

        def run() -> dict:
            with lanes.video(video_hint, stages):
                frames = extract(media, ctype, header=header, offset=offset if hlen else None, total=total)
                stages.mark("decode")
                if not frames.images:
                    return {"explicit": False, "decision": "undecodable", "score": None, "frames": 0,
                            "kind": frames.kind, "reason": frames.reason or "undecodable"}
                # A video the content type didn't announce (octet-stream MP4) still infers in the lane.
                late_video = frames.kind == "video" and not video_hint
                with lanes.video(late_video, stages), lanes.infer(stages):
                    res = combine(members, backbones, frames.images, is_image=frames.kind != "video")
                    stages.mark("infer")
            explicit = res["score"] >= THRESHOLD
            return {
                "explicit": explicit,
                "decision": "explicit" if explicit else "clean",
                "frames": len(frames.images),
                "kind": frames.kind,
                **res,
            }

        import anyio  # bundled with fastapi/starlette

        if video_hint:
            # Queue videos here, on the event loop, not in a worker thread: a backlog of videos
            # must never use up anyio's worker threads (40) and leave images without one.
            async with video_gate():
                result = await anyio.to_thread.run_sync(run)
        else:
            result = await anyio.to_thread.run_sync(run)
        result["model"] = model_name
        result["ms"] = int((time.monotonic() - started) * 1000)
        result["stages_ms"] = dict(stages.ms)
        log.info(f"{ctype or '?'} {len(body)}B -> {result['decision']} score={result['score']} "
                 f"frames={result['frames']} kind={result['kind']} "
                 f"{'reason=' + result['reason'] + ' ' if 'reason' in result else ''}"
                 f"{'ranged ' if hlen else ''}{result['ms']}ms [{stages.text()}]")
        return result

    return app
