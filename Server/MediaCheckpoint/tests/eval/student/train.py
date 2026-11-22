"""
Train the on-device student from cached teacher soft labels.

    python student/train.py --split /data/student/runs/RUN/split.csv \
        --images /data/openimages/feed --teacher /data/student/teacher/<teacher_id>.jsonl \
        --init /data/student/init/timm__mobilenetv3_large_100.ra_in1k \
        --out /data/student/runs/RUN --code-rev <git sha> [--epochs 30] [--device cpu]

Targets per image (common.soft_targets): the teacher ensemble's calibrated
score for each head, `explicit` (Falconsai) and `suggestive` (the AdamCodd
head). Loss = BCE(explicit, teacher) + (1 - alpha) * BCE(suggestive, teacher)
+ alpha * class-balanced BCE(suggestive, Open Images label), the last only
for block/pass rows. Open Images has no explicit ground truth, so the
explicit head learns from the teacher alone.

Model selection uses the split's holdout rows (train split), never the
evaluation manifest. Writes to --out: student.safetensors, run.json (teacher
model ids and revisions, weight and head SHA-256s, manifest and split
hashes, init weights, hyperparameters, timings) and train-log.jsonl.
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import os
import platform
import random
import signal
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from xcapture_guard import (APPROVALS, CaptureCheck, NewImageScreen, is_capture_file, is_xtest,  # noqa: E402
                            refuse_capture, strict_for)
from resume_state import decide, labels_sha256, set_aside_run  # noqa: E402
from common import HEADS, build_student, check_device, eval_transform, read_jsonl, sha256_bytes, sha256_file, \
    soft_targets, write_json  # noqa: E402

import torch  # noqa: E402
import torch.nn.functional as F  # noqa: E402
from PIL import Image, ImageFile  # noqa: E402
from torch.utils.data import DataLoader, Dataset  # noqa: E402

ImageFile.LOAD_TRUNCATED_IMAGES = True


def open_image(path: str, pre: int) -> Image.Image:
    """As tests/eval/score.py: first frame, RGB, longest side <= pre."""
    img = Image.open(path)
    img.seek(0)
    if pre:
        img.draft("RGB", (pre, pre))
    img = img.convert("RGB")
    if pre:
        img.thumbnail((pre, pre))
    return img


class Images(Dataset):
    def __init__(self, items: list[dict], tf, pre: int, feature_dim: int = 1):
        self.items, self.tf, self.pre, self.feature_dim = items, tf, pre, feature_dim

    def __len__(self) -> int:
        return len(self.items)

    def __getitem__(self, i: int):
        it = self.items[i]
        try:
            x = self.tf(open_image(it["path"], self.pre))
        except OSError as e:
            if it.get("capture"):
                # Capture file names are image hashes: never print them (retention may remove a file mid-run).
                raise OSError("a capture image could not be read (name withheld)") from None
            raise e
        ft = it.get("ft")
        return (x, torch.tensor(it["soft"], dtype=torch.float32), torch.tensor(it["hard"], dtype=torch.float32),
                torch.tensor(it.get("hw", 1.0), dtype=torch.float32),
                torch.zeros(self.feature_dim) if ft is None else torch.as_tensor(ft, dtype=torch.float32),
                torch.tensor(ft is not None))


def train_transform(size: int, mean, std, crop_min: float):
    from torchvision import transforms as T

    return T.Compose([
        T.RandomResizedCrop(size, scale=(crop_min, 1.0), ratio=(3 / 4, 4 / 3), antialias=True),
        T.RandomHorizontalFlip(),
        T.ColorJitter(0.2, 0.2, 0.2, 0.02),
        T.ToTensor(), T.Normalize(mean, std),
    ])


@torch.no_grad()
def ema_update(ema, model, decay: float) -> None:
    """v3f-ema: ema = decay * ema + (1 - decay) * model for parameters; buffers (BatchNorm statistics)
    are copied from the model."""
    for e, m in zip(ema.parameters(), model.parameters()):
        e.mul_(decay).add_(m.detach(), alpha=1 - decay)
    for e, m in zip(ema.buffers(), model.buffers()):
        e.copy_(m)


def student_forward(model, x):
    """(logits, penultimate features): the same logits as model(x), plus the features the
    classifier reads (timm: forward_head(pre_logits=True), then the classifier)."""
    feats = model.forward_head(model.forward_features(x), pre_logits=True)
    return model.get_classifier()(feats), feats


def feature_loss(proj, feats, ft, fm):
    """v3f: cosine distance between the projected student features and the teacher's embedding,
    over the images that have one."""
    if not bool(fm.any()):
        return feats.sum() * 0
    return (1 - F.cosine_similarity(proj(feats[fm]), ft[fm], dim=1)).mean()


def losses(logits, soft, hard, alpha: float, pos_w: float, neg_w: float, explicit_pos_weight: float = 1.0,
           hw=None):
    """(total, kd) per batch. hard = 1 block, 0 pass, -1 review/unknown.

    explicit_pos_weight (2e): images whose teacher explicit target is >= 0.5 count this many times
    in the explicit head's distillation loss (a weighted mean, so 1.0 is the plain mean). They are
    rare in Open Images, and gate A3 measures exactly that head."""
    per = F.binary_cross_entropy_with_logits(logits[:, 0], soft[:, 0], reduction="none")
    we = torch.where(soft[:, 0] >= 0.5, torch.full_like(per, explicit_pos_weight), torch.ones_like(per))
    kd_e = (we * per).sum() / we.sum()
    kd_s = F.binary_cross_entropy_with_logits(logits[:, 1], soft[:, 1])
    known = hard >= 0
    if known.any():
        w = torch.where(hard[known] > 0, pos_w, neg_w)
        if hw is not None:
            w = w * hw[known]  # per-row weight: X negatives count as hard negatives
        hl = (w * F.binary_cross_entropy_with_logits(logits[known, 1], hard[known], reduction="none")).sum() / w.sum()
    else:
        hl = logits.sum() * 0
    return kd_e + (1 - alpha) * kd_s + alpha * hl, kd_e + kd_s


@torch.inference_mode()
def evaluate(model, loader, device, alpha, pos_w, neg_w, explicit_pos_weight: float = 1.0) -> dict:
    model.eval()
    tot = kd = 0.0
    n = 0
    probs, softs, hards = [], [], []
    for x, soft, hard, hw, _ft, _fm in loader:
        x, soft, hard, hw = x.to(device), soft.to(device), hard.to(device), hw.to(device)
        logits = model(x)
        t, k = losses(logits, soft, hard, alpha, pos_w, neg_w, explicit_pos_weight, hw)
        tot += float(t) * len(x)
        kd += float(k) * len(x)
        n += len(x)
        probs.append(torch.sigmoid(logits).cpu())
        softs.append(soft.cpu())
        hards.append(hard.cpu())
    if not n:
        return {}
    p, s, h = torch.cat(probs), torch.cat(softs), torch.cat(hards)
    score, tscore = p.max(1).values, s.max(1).values
    block, passed = h == 1, h == 0
    return {
        "n": n, "loss": tot / n, "kd": kd / n,
        "mae": {hd: float((p[:, i] - s[:, i]).abs().mean()) for i, hd in enumerate(HEADS)},
        "agree_at_0.5": float(((score >= 0.5) == (tscore >= 0.5)).float().mean()),
        "recall_at_0.5": float((score[block] >= 0.5).float().mean()) if block.any() else None,
        "fpr_at_0.5": float((score[passed] >= 0.5).float().mean()) if passed.any() else None,
        "teacher_recall_at_0.5": float((tscore[block] >= 0.5).float().mean()) if block.any() else None,
        "teacher_fpr_at_0.5": float((tscore[passed] >= 0.5).float().mean()) if passed.any() else None,
    }


# Exit status after a clean yield (SIGTERM at the GPU window's close, or the live-classifier
# watchdog): state is saved mid-epoch and the next start resumes at the same batch. Non-zero, so
# pipeline.sh (set -e) stops instead of scoring a half-trained model.
YIELDED = 75
_yield_requested = False


def _request_yield(signum, frame) -> None:  # noqa: ARG001
    global _yield_requested
    _yield_requested = True


def restore_rng_state(state: dict) -> None:
    """Restore the saved torch and Python RNG states. `torch.load(map_location=cuda)` moves the
    saved torch state to the GPU, but `torch.set_rng_state` needs a CPU ByteTensor."""
    torch.set_rng_state(state["torch_rng"].cpu())
    random.setstate(state["python_rng"])


def cap_gpu_memory(device) -> None:
    """Keep this process within EVAL_GPU_MEM_MIB of the GPU the live classifier shares."""
    mib = os.environ.get("EVAL_GPU_MEM_MIB")
    if device.type == "cuda" and mib:
        index = device.index if device.index is not None else torch.cuda.current_device()
        total = torch.cuda.get_device_properties(index).total_memory
        torch.cuda.set_per_process_memory_fraction(min(1.0, int(mib) * 2**20 / total), index)


class EpochOrder(torch.utils.data.Sampler):
    """A fixed, seeded order per epoch, so a mid-epoch resume skips exactly the batches done."""

    def __init__(self, n: int, batch: int, seed: int, drop_last: bool):
        self.n, self.batch, self.seed, self.drop_last = n, batch, seed, drop_last
        self.epoch, self.start_batch = 0, 0

    def batches_per_epoch(self) -> int:
        return self.n // self.batch if self.drop_last else math.ceil(self.n / self.batch)

    def set_epoch(self, epoch: int, start_batch: int = 0) -> None:
        self.epoch, self.start_batch = epoch, start_batch

    def _order(self) -> list[int]:
        g = torch.Generator()
        g.manual_seed(self.seed * 1_000_003 + self.epoch)
        order = torch.randperm(self.n, generator=g).tolist()
        return order[: self.batches_per_epoch() * self.batch] if self.drop_last else order

    def __iter__(self):
        return iter(self._order()[self.start_batch * self.batch:])

    def __len__(self) -> int:
        return max(0, len(self._order()) - self.start_batch * self.batch)


# Arguments that change what training computes. Workers, device and output path don't.
RESUME_KEYS = ("arch", "size", "epochs", "batch", "accum", "lr", "wd", "alpha", "crop_min", "pre", "seed",
               "explicit_pos_weight", "feature_weight", "ema_decay", "select")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--split", required=True)
    ap.add_argument("--images", required=True)
    ap.add_argument("--teacher", required=True, action="append",
                    help="CACHE/<teacher_id>.jsonl from teacher.py; repeat for further caches of the same teacher")
    ap.add_argument("--extra-split", action="append", default=[],
                    help="more training rows (id, file, expect, role=train, optional weight), e.g. X-train")
    ap.add_argument("--extra-screen", action="append", default=[],
                    help="child-screen results (child_calibrate.py screen) for --extra-split rows that aren't capture images")
    ap.add_argument("--init", help="pinned ImageNet-1k init (download_model.py dir); omit to train from scratch")
    ap.add_argument("--arch", default="mobilenetv3_large_100")
    ap.add_argument("--size", type=int, default=224)
    ap.add_argument("--epochs", type=int, default=30)
    ap.add_argument("--batch", type=int, default=64)
    ap.add_argument("--accum", type=int, default=1,
                    help="gradient accumulation: micro-batches of batch/accum, one optimizer step per batch "
                         "(smaller GPU footprint, same effective batch and epoch order). Not bit-identical to "
                         "accum=1: BatchNorm statistics and the class-balanced hard-label term are per micro-batch, "
                         "and holdout loss is averaged over micro-batches")
    ap.add_argument("--lr", type=float, default=1e-3)
    ap.add_argument("--wd", type=float, default=0.02)
    ap.add_argument("--alpha", type=float, default=0.3, help="weight of the Open Images label on the suggestive head")
    ap.add_argument("--crop-min", type=float, default=0.5)
    ap.add_argument("--explicit-pos-weight", type=float, default=1.0,
                    help="2e: weight of teacher-explicit images (target >= 0.5) in the explicit head's loss")
    ap.add_argument("--feature-teacher", help="v3f: teacher embeddings (teacher_features.py .npz, by image sha256)")
    ap.add_argument("--feature-weight", type=float, default=0.0,
                    help="v3f: weight of the cosine feature-distillation loss (0 = off)")
    ap.add_argument("--ema-decay", type=float, default=0.0,
                    help="v3f-ema: exponential moving average of the weights per optimizer step (0 = off)")
    ap.add_argument("--select", choices=["best", "last"], default="best",
                    help="which checkpoint is saved: lowest holdout loss (best) or the final epoch (last)")
    ap.add_argument("--pre", type=int, default=512)
    ap.add_argument("--workers", type=int, default=0)
    ap.add_argument("--device", default="cpu")
    ap.add_argument("--seed", type=int, default=11)
    ap.add_argument("--restart", action="store_true",
                    help="start over when train-state.pt is from different arguments or inputs (the old state and outputs move to set-aside-<time>/)")
    ap.add_argument("--out", required=True)
    ap.add_argument("--code-rev", default="unknown", help="git commit of this pipeline (git rev-parse HEAD)")
    a = ap.parse_args()
    # First, before anything slow: a stop request during start-up must not wait for a SIGKILL.
    signal.signal(signal.SIGTERM, _request_yield)
    refuse_capture(a.images, "training")
    check_device(a.device)
    torch.manual_seed(a.seed)
    random.seed(a.seed)
    torch.set_num_threads(int(os.environ.get("TORCH_THREADS", "4")))
    device = torch.device(a.device)
    cap_gpu_memory(device)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()

    metas = [json.loads(Path(t).with_suffix(".json").read_text()) for t in a.teacher]
    if len({m["teacher_id"] for m in metas}) != 1:
        raise SystemExit("all --teacher caches must come from the same teacher")
    teacher_meta = metas[0]
    spec = teacher_meta["spec"]
    labels = {}
    for t in a.teacher:
        labels.update({r["sha256"]: r for r in read_jsonl(t)})
    rows = list(csv.DictReader(open(a.split, encoding="utf-8")))
    extra = []
    for path in a.extra_split:
        extra += [{**r, "role": "train", "_new": True} for r in csv.DictReader(open(path, encoding="utf-8"))]
    items = {"train": [], "holdout": []}
    image_hashes, missing, x_rows, used_labels = [], 0, 0, []
    x_folders: set[str] = set()
    capture_check, capture_rows = CaptureCheck(), {"x": 0, "instagram": 0}
    new_screen, excluded_child_screen = NewImageScreen(a.extra_screen), 0
    for r in rows + extra:
        path = os.path.join(a.images, r.get("file") or f"{r['id']}.jpg")
        folder = os.path.dirname(path)
        from_capture = is_capture_file(path)
        if from_capture and folder not in x_folders:
            refuse_capture(folder, "training")  # approval, once per capture folder
            x_folders.add(folder)
        try:
            h = sha256_bytes(Path(path).read_bytes())
        except OSError:
            if from_capture:
                raise SystemExit("refusing: a capture image in the training rows could not be read (name withheld)") from None
            raise
        if from_capture and is_xtest(h):
            raise SystemExit("refusing: an X-test or IG-test image is in the training rows (the 20% hash split is never trained on)")
        # The gate, source, kind, split and child screen, whatever CSV this row came from.
        # Teacher-positive or middle-band images (or no teacher label) use the strict child threshold.
        strict = strict_for((labels.get(h) or {}).get("score"))
        source = capture_check.source(folder, h, strict) if from_capture else None
        if r.get("_new") and not from_capture and not new_screen.passes(h, strict):
            excluded_child_screen += 1  # every new non-capture image: the pre-registered child screen, fail closed
            continue
        if h not in labels:
            missing += 1
            continue
        image_hashes.append(h)
        x_rows += from_capture
        if source:
            capture_rows[source] += 1
        st = soft_targets(labels[h], spec)
        hard = {"block": 1.0, "pass": 0.0}.get(r["expect"], -1.0)
        used_labels.append((h, [st[hd] for hd in HEADS]))
        item = {"path": path, "soft": [st[hd] for hd in HEADS], "hard": hard,
                "hw": float(r.get("weight") or 1.0), "capture": from_capture, "sha": h}
        items[r.get("role") or "train"].append(item)
    if missing:
        print(f"WARNING: {missing} images have no teacher label (run teacher.py on this split)", file=sys.stderr)
    if not items["train"]:
        raise SystemExit("no labelled training images")
    feature_dim, feature_cover = 1, None
    if a.feature_weight > 0:
        if not a.feature_teacher:
            raise SystemExit("--feature-weight needs --feature-teacher")
        import numpy as np
        z = np.load(a.feature_teacher)
        index = {str(s): i for i, s in enumerate(z["sha256"])}
        emb = z["emb"]
        feature_dim = int(emb.shape[1])
        for it in items["train"]:
            j = index.get(it["sha"])
            it["ft"] = None if j is None else emb[j].astype("float32")
        feature_cover = sum(it.get("ft") is not None for it in items["train"])
        print(f"feature teacher: {feature_cover} of {len(items['train'])} training images", file=sys.stderr)
    n_pos = sum(it["hard"] == 1 for it in items["train"])
    n_neg = sum(it["hard"] == 0 for it in items["train"])
    pos_w, neg_w = 0.5 / max(n_pos, 1), 0.5 / max(n_neg, 1)

    init_file, init = None, None
    if a.init:
        init_dir = Path(a.init)
        init_file = str(init_dir / "model.safetensors")
        pins_path = init_dir.parent / "pins.json"
        pins = json.loads(pins_path.read_text()) if pins_path.exists() else {}
        model_id = init_dir.name.replace("__", "/")
        init = {"model_id": model_id, "revision": pins.get(model_id, "unpinned"),
                "weights_sha256": sha256_file(init_file),
                "pretraining_data": "ImageNet-1k (see docs/ON-DEVICE-MODEL.md, licences)"}
    model = build_student(a.arch, init_file).to(device)
    cfg = model.pretrained_cfg
    mean, std = list(cfg.get("mean", (0.485, 0.456, 0.406))), list(cfg.get("std", (0.229, 0.224, 0.225)))
    if a.accum < 1 or a.batch % a.accum:
        raise SystemExit("--batch must be a multiple of --accum")
    micro = a.batch // a.accum
    order = EpochOrder(len(items["train"]), a.batch, a.seed, drop_last=len(items["train"]) > a.batch)
    tr = DataLoader(Images(items["train"], train_transform(a.size, mean, std, a.crop_min), a.pre, feature_dim),
                    batch_size=micro, sampler=order, num_workers=a.workers, drop_last=order.drop_last)
    per_epoch = order.batches_per_epoch()
    ho = DataLoader(Images(items["holdout"], eval_transform(a.size, mean, std), a.pre, feature_dim),
                    batch_size=micro, num_workers=a.workers)
    # v3f: a projection from the student's penultimate features to the teacher's embedding. It is
    # trained with the student and saved only in the training state, never in student.safetensors,
    # so the exported network is unchanged.
    # The features the classifier reads (timm: head_hidden_size, e.g. 1,280 for MobileNetV3-L; num_features is
    # the 960-d input to its head conv).
    head_dim = getattr(model, "head_hidden_size", None) or model.num_features
    proj = torch.nn.Linear(head_dim, feature_dim).to(device) if a.feature_weight > 0 else None
    params = list(model.parameters()) + (list(proj.parameters()) if proj is not None else [])
    ema = None
    if a.ema_decay > 0:
        import copy
        if not 0 < a.ema_decay < 1:
            raise SystemExit("--ema-decay must be in (0, 1)")
        ema = copy.deepcopy(model).eval()
        for q in ema.parameters():
            q.requires_grad_(False)
    opt = torch.optim.AdamW(params, lr=a.lr, weight_decay=a.wd)
    total = max(1, a.epochs * per_epoch)
    warm = max(1, int(0.05 * total))
    sched = torch.optim.lr_scheduler.LambdaLR(
        opt, lambda s: (s + 1) / warm if s < warm else 0.5 * (1 + math.cos(math.pi * (s - warm) / max(1, total - warm))))

    # Resume: an interrupted run (WSL shutdown, OOM kill) restarts at the epoch after the last one
    # completed. The state file pins the arguments and inputs that shape training, so a resume
    # with anything different never mixes two runs: it stops, or with --restart it renames the old
    # state and starts over. It never overwrites a state it didn't resume.
    state_path = out / "train-state.pt"
    fingerprint = {k: getattr(a, k) for k in RESUME_KEYS}
    fingerprint.update(split_sha256=sha256_file(a.split), teacher_sha256=[sha256_file(t) for t in a.teacher],
                       extra_split_sha256=[sha256_file(e) for e in a.extra_split],
                       init_sha256=init["weights_sha256"] if init else None, train_batches=per_epoch,
                       order="epoch-permutation-v1", labels_sha256=labels_sha256(used_labels))
    if proj is not None:
        fingerprint["feature_teacher_sha256"] = sha256_file(a.feature_teacher)
    best, best_epoch, log, first_epoch, resumed_from = math.inf, -1, [], 0, None
    start_batch, carried_loss, carried_seen, carried_seconds = 0, 0.0, 0, 0.0
    if state_path.exists():
        state = torch.load(state_path, map_location="cpu", weights_only=False)  # load_state_dict moves model and optimizer to the device
        action, differ = decide(state.get("fingerprint"), fingerprint, a.restart)
        if action == "refuse":
            print(f"refusing: train-state.pt is from different arguments or inputs ({', '.join(differ)}). "
                  "Re-run with --restart (pipeline.sh: RESTART=1) to start over; the old state and outputs "
                  "will be moved to set-aside-<time>/, not deleted.", file=sys.stderr)
            return 2
        if action == "restart":
            print(f"WARNING: train-state.pt differs in {', '.join(differ)}; old state and outputs moved to "
                  f"{set_aside_run(out, datetime.now()).name}/; starting over", file=sys.stderr)
        else:
            model.load_state_dict(state["model"])
            if ema is not None:
                ema.load_state_dict(state["ema"])
            if proj is not None:
                proj.load_state_dict(state["proj"])
            opt.load_state_dict(state["optimizer"])
            sched.load_state_dict(state["scheduler"])
            restore_rng_state(state)
            best, best_epoch, log = state["best"], state["best_epoch"], state["log"]
            first_epoch = resumed_from = state["epoch"] + 1
            partial = state.get("partial")
            if partial:
                first_epoch = resumed_from = partial["epoch"]
                start_batch = partial["batches"]
                carried_loss, carried_seen, carried_seconds = partial["run_loss"], partial["seen"], partial["seconds"]
                print(f"resuming epoch {partial['epoch']} at batch {start_batch} of {per_epoch}", file=sys.stderr)
            else:
                print(f"resuming after epoch {state['epoch']} of {a.epochs}", file=sys.stderr)
    def save_state(epoch_done: int, partial: dict | None) -> None:
        tmp = out / "train-state.pt.tmp"
        torch.save({"fingerprint": fingerprint, "epoch": epoch_done, "model": model.state_dict(),
                    "proj": proj.state_dict() if proj is not None else None,
                    "ema": ema.state_dict() if ema is not None else None,
                    "optimizer": opt.state_dict(), "scheduler": sched.state_dict(),
                    "torch_rng": torch.get_rng_state(), "python_rng": random.getstate(),
                    "best": best, "best_epoch": best_epoch, "log": log, "partial": partial}, tmp)
        os.replace(tmp, state_path)

    if _yield_requested:
        print("yielded: before training started", file=sys.stderr)
        return YIELDED
    for epoch in range(first_epoch, a.epochs):
        model.train()
        t0, seen, run_loss = time.monotonic(), carried_seen, carried_loss
        done = start_batch
        order.set_epoch(epoch, start_batch)
        opt.zero_grad(set_to_none=True)
        pending = 0
        for x, soft, hard, hw, ft, fm in tr:
            x, soft, hard, hw = x.to(device), soft.to(device), hard.to(device), hw.to(device)
            if proj is not None:
                logits, feats = student_forward(model, x)
                loss, _ = losses(logits, soft, hard, a.alpha, pos_w, neg_w, a.explicit_pos_weight, hw)
                loss = loss + a.feature_weight * feature_loss(proj, feats, ft.to(device), fm.to(device))
            else:
                loss, _ = losses(model(x), soft, hard, a.alpha, pos_w, neg_w, a.explicit_pos_weight, hw)
            (loss / a.accum).backward()
            run_loss += float(loss) * len(x)
            seen += len(x)
            pending += 1
            if pending < a.accum:
                continue
            # One optimizer step per full batch; a yield can only land here.
            opt.step()
            sched.step()
            if ema is not None:
                ema_update(ema, model, a.ema_decay)
            opt.zero_grad(set_to_none=True)
            pending = 0
            done += 1
            if _yield_requested:
                save_state(epoch - 1, {"epoch": epoch, "batches": done, "run_loss": run_loss, "seen": seen,
                                       "seconds": carried_seconds + time.monotonic() - t0})
                print(f"yielded: epoch {epoch} batch {done} of {per_epoch} saved", file=sys.stderr)
                return YIELDED
        if pending:
            # A partial last batch (only when the set is smaller than one batch, so drop_last is off):
            # rescale the gradients summed with 1/accum to the micro-batches actually seen, then step.
            for param in params:
                if param.grad is not None:
                    param.grad.mul_(a.accum / pending)
            opt.step()
            sched.step()
            if ema is not None:
                ema_update(ema, model, a.ema_decay)
            opt.zero_grad(set_to_none=True)
            pending = 0
            done += 1
        elapsed = carried_seconds + time.monotonic() - t0
        start_batch, carried_loss, carried_seen, carried_seconds = 0, 0.0, 0, 0.0
        scored = ema if ema is not None else model  # the weights that would be saved
        ev = evaluate(scored, ho, device, a.alpha, pos_w, neg_w, a.explicit_pos_weight)
        entry = {"epoch": epoch, "train_loss": run_loss / max(seen, 1), "seconds": round(elapsed, 1),
                 "holdout": ev}
        log.append(entry)
        print(json.dumps(entry), file=sys.stderr)
        crit = ev.get("loss", run_loss / max(seen, 1))
        # --select best: the lowest holdout loss so far. --select last (pre-registered for v3f-ema): the
        # final epoch only, so holdout loss never picks the checkpoint.
        if (a.select == "best" and crit < best) or (a.select == "last" and epoch == a.epochs - 1):
            best, best_epoch = (crit, epoch) if a.select == "best" else (crit if crit < best else best, epoch)
            from safetensors.torch import save_file
            tmp = out / "student.safetensors.tmp"
            save_file({k: v.detach().cpu().contiguous() for k, v in scored.state_dict().items()}, str(tmp))
            os.replace(tmp, out / "student.safetensors")
        save_state(epoch, None)
        if _yield_requested:
            print(f"yielded: after epoch {epoch}", file=sys.stderr)
            return YIELDED
    with open(out / "train-log.jsonl", "w", encoding="utf-8") as f:
        for e in log:
            f.write(json.dumps(e) + "\n")

    import timm
    import torchvision

    split_meta_path = Path(a.split).with_suffix(".json")
    here = Path(__file__).resolve().parent
    run = {
        "run_id": out.name,
        "created_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "code_rev": a.code_rev,
        "code_sha256": {p.name: sha256_file(p) for p in sorted(here.glob("*.py"))},
        "data": {
            "source": "Open Images V7 train split only (images CC BY 2.0, labels CC BY 4.0)",
            "split_sha256": sha256_file(a.split),
            "split": json.loads(split_meta_path.read_text()) if split_meta_path.exists() else None,
            "extra_splits": [{"path": e, "sha256": sha256_file(e)} for e in a.extra_split],
            "extra_screens": [{"path": e, "sha256": sha256_file(e)} for e in a.extra_screen],
            "excluded_child_screen": excluded_child_screen,
            "image_set_sha256": sha256_bytes("\n".join(sorted(image_hashes)).encode()),
            "train_images": len(items["train"]), "holdout_images": len(items["holdout"]),
            "train_block": n_pos, "train_pass": n_neg, "missing_teacher_labels": missing,
            "x_capture": {"rows": x_rows, "rows_by_source": capture_rows, "approvals": APPROVALS} if x_rows else None,
        },
        "teacher": teacher_meta,
        "init": init,
        "student": {"arch": a.arch, "size": a.size, "mean": mean, "std": std, "heads": list(HEADS),
                    "resize": "squash to size x size, bilinear", "score": "max(sigmoid(heads))",
                    "params": sum(p.numel() for p in model.parameters())},
        "train": {"epochs": a.epochs, "batch": a.batch, "accum": a.accum, "explicit_pos_weight": a.explicit_pos_weight,
                  "ema_decay": a.ema_decay, "select": a.select,
                  "feature_distillation": None if proj is None else {
                      "teacher": "falconsai pooled ViT embedding (teacher_features.py)", "weight": a.feature_weight,
                      "teacher_sha256": sha256_file(a.feature_teacher), "covered_train_images": feature_cover,
                      "loss": "cosine distance", "projection": f"linear {head_dim}->{feature_dim}, not exported"},
                  "lr": a.lr, "wd": a.wd, "alpha": a.alpha,
                  "crop_min": a.crop_min, "pre": a.pre, "seed": a.seed, "device": a.device,
                  "threads": torch.get_num_threads(), "best_epoch": best_epoch,
                  "resumed_from_epoch": resumed_from,
                  "seconds": round(time.monotonic() - started, 1),
                  "epoch_seconds_total": round(sum(e["seconds"] for e in log), 1)},
        "holdout": log[best_epoch]["holdout"] if best_epoch >= 0 else None,
        "environment": {"python": platform.python_version(), "torch": torch.__version__, "timm": timm.__version__,
                        "torchvision": torchvision.__version__, "machine": platform.machine()},
    }
    write_json(out / "run.json", run)
    print(f"run {out.name}: {len(items['train'])} train / {len(items['holdout'])} holdout, best epoch {best_epoch}, "
          f"{run['train']['seconds']}s on {a.device}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
