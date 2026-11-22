# On-device student: distillation pipeline

This directory distils the live `vit` ensemble (`falconsai@0.5,head-adamcodd@0.2`) into a small two-head student for Core ML. The plan, candidates, gates and device method are in [`docs/ON-DEVICE-MODEL.md`](../../../../../docs/ON-DEVICE-MODEL.md). The licence rules come from [`docs/LICENSING-AND-PROVENANCE.md`](../../../../../docs/LICENSING-AND-PROVENANCE.md), section 4.

It lives under `tests/eval/` for three reasons. It reuses `run.sh`, which gives a throwaway container with no network, a CPU cap, read-only code and data outside git. It reuses `score.py`'s image handling and `report.py`'s tables, so student numbers compare directly with the `vit` and `light` rows. And nothing in it ships in the classifier image.

## Rules

- **Data:** Open Images V7 **train** rows only (`split.py` refuses anything else), plus teacher soft labels. Evaluation uses `manifest-valtest.csv` and is never used to choose anything. No archive or research set. No user or phone media.
- **Teachers:** only Falconsai and AdamCodd at the pinned revisions in `/models/pins.json`, with the committed heads. `teacher.py` refuses any other backbone. CLIP, Freepik and NudeNet are not teachers.
- **Provenance:** every run writes `run.json` with:
  - the teacher model ids and revisions;
  - the SHA-256 of each teacher weight file and head;
  - the source manifest's and split's SHA-256, and a hash of the image set;
  - the init weights' id, revision and SHA-256;
  - the code revision.

  The Core ML file carries the same ids in its metadata.
- **Nothing from here goes in git** except code. Images, manifests, teacher caches, weights, `.mlpackage` files and reports stay under `~/.local/share/openbrick/still-recall/student/`.
- **GPU:** approved for use at any time (the maintainer, 17 November 2026), but only through `tests/eval/gpu_guard.py`, because the live filter's classifier shares the GTX 1060. `run.sh` refuses `EVAL_GPU=1` outside the guard, and `pipeline.sh` still also needs `STILL_GPU_APPROVED=yes`. The guard stops the job's containers when the live classifier's `/healthz` check fails, its median image latency over a minute exceeds 2× its 7-day median, or GPU memory passes 5,600 MiB. `train.py` saves a mid-epoch checkpoint on SIGTERM and exits 75; `teacher.py` flushes and exits 75. The guard resumes after 10 healthy minutes plus a growing backoff, at most 6 times a day, and writes one count-only line per event to `~/.local/state/still/gpu-guard.log`.

## Files

| File | What it does |
|---|---|
| `split.py` | Stratified subset of `manifest-train.csv` (rows whose image exists), with a holdout by id hash. Keeps id, category, expect and labels; drops author and URL. |
| `teacher.py` | Teacher soft labels through the service's own path (`frames.extract` → `scorers.load` → `ensemble.combine`), cached by image SHA-256 in `teacher/<teacher_id>.jsonl`. |
| `train.py` | timm student (default MobileNetV3-Large) from a pinned ImageNet-1k init. Heads `explicit` and `suggestive`, BCE to the calibrated teacher scores, plus Open Images labels on `suggestive`. |
| `score_student.py` | Scores a manifest in `score.py`'s row format. |
| `compare.py` | `report.py` tables for `vit`, `light` and the student on the same images, plus accuracy gates A1 to A3. |
| `export_coreml.py` | `.mlpackage` in fp16, int8 or N-bit palettized form, with BatchNorm folded first. Scores the PyTorch twin of each variant and records sizes and op counts. |
| `check_coreml_mac.py` | **macOS only.** Core ML predictions against the twin (parity gate). |
| `pipeline.sh` | All of the above in order, through `../run.sh`. |
| `Dockerfile`, `requirements.txt` | `still-student-eval:local`: the eval image plus pinned coremltools 9.0. |

`compare.py` reports shared coverage across every requested baseline and student head. Accuracy gates are `INCOMPLETE` unless every manifest image has valid scores from every requested system, with at least 20 block images, 20 pass images and 20 teacher positives. These are minimum sanity checks, not proof that a sample is representative or statistically sufficient; use the full held-out evaluation set. Partial-sample tables are descriptive only, not evidence that a model meets the gates. The command exits zero even for failed or incomplete gates; inspect its report.

## What does not run on Linux

coremltools 9.0 on Linux can convert, compress (`linear_quantize_weights`, `PostTrainingPalettizer`) and save `.mlpackage` files. Its wheel has no Core ML runtime (`coremltools.libcoremlpython`), so three steps need a Mac:

- `MLModel.predict` (the parity check);
- compiling to `.mlmodelc` (`xcrun coremlcompiler`);
- Xcode's Core ML performance report, which shows which compute unit runs each op.

The Linux accuracy numbers come from PyTorch twins that carry the same compressed weights. They don't include Core ML's float16 arithmetic, which is what the Mac parity check covers.

## Commands

Run all commands from `Server/MediaCheckpoint`. Data lives in `D=~/.local/share/openbrick/still-recall`.

### One-time setup

```bash
# Image with its own tag (never a live tag). Needs network for PyPI.
docker build -t still-student-eval:local tests/eval/student

# Pinned ImageNet-1k init, into its own directory. Reuses the classifier's
# fetcher: safetensors and json only, no pickles; writes pins.json.
mkdir -p $D/student/init
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e HF_HUB_OFFLINE=0 -e MODELS_DIR=/init \
  -e MODEL_PINS=timm/mobilenetv3_large_100.ra_in1k@96f46a1c52932f27492dff66c72378eb99b443a7 \
  -v $D/student/init:/init -v "$PWD/classifier:/app:ro" still-student-eval:local python /app/download_model.py
```

Pins for the other candidates in the doc, if they are compared later (fetch them the same way):

```text
timm/mobilenetv3_small_100.lamb_in1k@76b303ec28c466e9df37f4745dfb7aef20ab87ae
timm/tf_efficientnet_lite0.in1k@e074755b39c3cd8ca77d917a7cfb62e70da6bf88
timm/efficientnet_b0.ra_in1k@1b5383e5f79cc0f7fc067e372f8f26a5fa73f26a
```

### CPU dry run (pipeline check only; this is what ran, also as `EVAL_CPUS=4 RUN=dry-20261110b`)

```bash
EVAL_CPUS=6 RUN=dry-20261110 LIMIT=500 HOLDOUT=0.2 EPOCHS=1 BATCH=32 \
  NOTE="CPU dry run: pipeline check only; the accuracy is meaningless." \
  tests/eval/student/pipeline.sh
# -> $D/student/runs/dry-20261110/{report.md,run.json,coreml/export.json,timings.txt}
```

### Full run: **needs the maintainer's approval; not run**

The teacher pass over the whole train manifest is CPU-heavy. At the dry run's measured rate it takes several hours (see the doc). Training is the GPU step. Run both when the phone filter can tolerate the load:

```bash
EVAL_GPU=1 STILL_GPU_APPROVED=yes DEVICE=cuda TEACHER_DEVICE=cuda \
EVAL_CPUS=6 EVAL_SHM=2g WORKERS=4 RUN=v1-$(date +%Y%m%d) LIMIT=0 HOLDOUT=0.1 EPOCHS=30 BATCH=64 \
  NOTE="Student v1, full Open Images train manifest." \
  tests/eval/student/pipeline.sh
```

For a CPU-only teacher pass (no GPU, slower), drop `TEACHER_DEVICE=cuda`. You can label first and train later, because the cache makes the second run reuse every label:

```bash
EVAL_CPUS=6 tests/eval/run.sh student/split.py --manifest /data/openimages/manifest-train.csv \
  --images /data/openimages/feed --out /data/student/runs/v1/split.csv --holdout 0.1
EVAL_IMAGE=still-student-eval:local EVAL_CPUS=6 tests/eval/run.sh student/teacher.py \
  --split /data/student/runs/v1/split.csv --images /data/openimages/feed --cache /data/student/teacher
```

### GPU run, under the guard

```bash
cd Server/MediaCheckpoint
python3 tests/eval/gpu_guard.py run --name v2b -- env EVAL_GPU=1 STILL_GPU_APPROVED=yes DEVICE=cuda \
  TEACHER_DEVICE=cuda EVAL_CPUS=6 EVAL_CPU_SHARES=256 EVAL_MEMORY=7g EVAL_SHM=2g WORKERS=2 RUN=v2b-$(date +%Y%m%d) \
  tests/eval/student/pipeline.sh
python3 tests/eval/gpu_guard.py status     # live classifier health, GPU memory, last 10 log lines
```

Run it as the user systemd service `tests/eval/systemd/still-gpu-guard@.service` (`Restart=no`, because the guard does its own retries; `TimeoutStopSec=300`), with the reaper timer `still-gpu-guard-reaper.timer` installed and active. The guard refuses to start without it. Re-running the same command resumes, even mid-epoch. **A state from different arguments or inputs is never overwritten.** train.py refuses to start (exit 2, which the guard doesn't retry). Re-run with `RESTART=1` to start over, which moves the old state and outputs to `set-aside-<time>/` in the run folder. Runs started on code before #40 hit this, because the epoch order is part of the fingerprint. Teacher labels are pinned by the hash of the labels the run uses, not the shared cache file, so other runs labelling new images don't block a resume.

### On a Mac (after export)

Copy `coreml/Student-*.mlpackage`, `twin-valtest.jsonl`, `manifest-valtest.csv` and the `feed/` images. They are CC BY images, so keep them out of git there too.

```bash
python3 -m venv .venv && . .venv/bin/activate
pip install coremltools==9.0 pillow==11.0.0 numpy==2.1.3
python3 check_coreml_mac.py --model Student-pal6.mlpackage --twin twin-valtest.jsonl \
  --name student-RUN-pal6 --manifest manifest-valtest.csv --images feed/ --units cpu_and_ne
xcrun coremlcompiler compile Student-pal6.mlpackage out/ && du -sh out/Student-pal6.mlmodelc
```

Then open the `.mlpackage` in Xcode, choose Performance, and pick a connected iPhone 13. That gives per-op compute units and a first latency reading. The gate measurement itself is spike S4 in the doc.

## Outputs per run (`$D/student/runs/RUN/`)

- `split.csv`, `split.json`: chosen ids and hashes.
- `run.json`: provenance, hyperparameters, holdout metrics and timings.
- `student.safetensors`: the weights. Never commit them.
- `train-log.jsonl`: per-epoch losses and holdout metrics.
- `valtest.jsonl`, `twin-valtest.jsonl`: scores only.
- `coreml/Student-<variant>.mlpackage`, `coreml/export.json`: models, sizes and op counts.
- `report.md`: the comparison and gates.
- `timings.txt`: seconds per step.
