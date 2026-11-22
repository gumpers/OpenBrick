# Hardware and VM targets

Status: 2026-11-04, branch `feat/commercial-media-checkpoint`. Each figure
is marked **measured** (on this branch, with the method stated),
**reported** (from the prototype thread, not re-measured) or **assumed**.

## What the box does, in resource terms

| Component | CPU | Memory | Disk | Notes |
|---|---|---|---|---|
| Tailscale node | low | ~50 MiB | small | Only in tailnet mode |
| CoreDNS | negligible | ~20 MiB | none | Answers a handful of names |
| Checkpoint (mitmproxy + addon) | moderate under load; TLS for every media request | 150 to 300 MiB (assumed) | verdict cache, a few MB a day | Buffers each media body in memory while it is classified |
| `light` classifier (ONNX int8, CPU) | the main cost | 236 MiB after the benchmark run (**measured**) | image 1.26 GB | Same model as `vit` |
| `vit` classifier (torch) | GPU, or heavy on CPU | 457 MiB on CPU (**measured**) | image 9.9 GB with CUDA | Optional on CPU-only boxes |

## Classifier speed

Current default members (`docs/classifier-evaluation.md`), measured
2026-11-04 on branch `feat/media-classifier-recall` with
`tests/eval/serve_bench.sh` (built image, HTTP, `--cpus 4`, 40 images and
12 clips, 3 timed calls each after a warm-up):

| Setup | Image p50 / p95 | Video (8 frames) p50 / p95 | Status |
|---|---|---|---|
| `vit` GPU GTX 1060, Falconsai + AdamCodd head | 120 / 131 ms | 1.0 / 1.8 s | measured |
| `vit` GPU, Falconsai only (previous members) | 43 / 48 ms | 0.54 / 1.1 s | measured |
| `light` int8, 4 cores Ryzen 7 2700, AdamCodd-224 + head (current) | 349 / 385 ms | 2.5 / 3.3 s | measured |
| `light` int8, 4 cores Ryzen 7 2700, Falconsai + head (first version) | 293 / 352 ms | 2.3 / 3.2 s | measured |
| `vit` CPU with the GPU members | ~2 s | ~16 s | measured under load; app.py now picks the CPU members when no GPU is visible |
| `light` on Intel N100 (4 cores) | ~400 to 600 ms | ~3 to 5 s | assumed; set `VIDEO_MAX_FRAMES=6` if video is too slow |

Earlier Falconsai-only figures (before the frame changes): `vit` torch
CPU 445 / 536 ms and `light` 296 / 357 ms per image on 4 Ryzen cores, `vit`
on the 1060 ~36 ms (reported), measured as follows.

Method for the measured rows: `tests/bench/bench.py`, 30 benign images
(640x360 to 1080x1350, JPEG and PNG), one warm-up then 3 timed calls
each, end to end over HTTP, container limited with `--cpus 4`.

What the numbers mean for the user: a fresh image in a feed waits for the
classifier before it appears, so CPU-only boxes add roughly a third to half
a second per new image. Repeat views are served from the verdict cache.
Feeds load several images at once; with `MAX_CONCURRENT=2` a burst queues.
That is acceptable for a self-control product and borderline for a parent
watching a teen scroll quickly. Video is the harder case.

## Targets

### Tier 1: bundled fanless mini PC

| Item | Spec |
|---|---|
| CPU | Intel N100 or N150 (4 cores, AVX2, no usable GPU) |
| RAM | 16 GB (8 GB works; 16 GB leaves room for a second backend and updates) |
| Storage | 256 GB NVMe (images ~3 GB, logs and cache small) |
| Network | 2.5 GbE or GbE; Wi-Fi not used |
| OS | Debian 12 or Ubuntu 24.04 LTS, Docker CE, unattended security updates |
| Backends | `light` only (`CLASSIFIERS=classifier-light`, config `"order": ["light"]`) |
| Power | ~6 to 10 W typical (assumed) |
| Retail | about AU$350 to 450 complete (from the assessment's sources) |

Gate before bundling: run `bench.py` on the actual unit with real feed
images and a labelled set; accept if image p95 is under 800 ms and the
labelled false-negative rate matches `vit` within a margin to be agreed.

### Tier 2: bring your own, with an NVIDIA GPU

| Item | Spec |
|---|---|
| GPU | NVIDIA with 4 GB or more and a current driver (GTX 1060 6 GB proven) |
| CPU / RAM | any x86-64, 16 GB |
| OS | Linux with nvidia-container-toolkit, or Windows 11 + WSL2 (the maintainer's PC) |
| Backends | `vit` on GPU, `light` on CPU as fallback (`up.sh` default when the nvidia runtime is present) |

### Tier 2: bring your own, CPU only

Any always-on x86-64 machine with 4 or more cores from the last six years,
8 GB RAM, 40 GB free disk, Docker. Same as Tier 1 for configuration.

### VM / home lab

| Platform | Notes |
|---|---|
| Proxmox VM | 4 vCPU (host CPU type, so AVX2 is visible), 8 GB, 40 GB. Tailnet mode needs `/dev/net/tun` (present in a full VM). |
| Proxmox LXC | Possible with `/dev/net/tun` passed through and nesting on; not tested. |
| Unraid / Synology Container Manager | Docker Compose works; LAN mode needs a dedicated IP (macvlan) to own ports 53 and 443. Synology DSM already uses 443 on the host IP. |

Minimums: 4 GB RAM for checkpoint and DNS without a local classifier;
8 GB with `light`; 12 GB with `vit` on CPU.

### Not recommended for v1

- Raspberry Pi 5 (8 GB): onnxruntime has arm64 wheels, so `light` should
  run, but ViT-base on four Cortex-A76 cores is assumed to be well over a
  second per image. Measure before offering it.
- Jetson Orin Nano: fast, but now US$399 for the developer kit, which
  pushes the bundle price too high (assessment, section 7).

## Network requirements

- Tailnet mode: the box joins the customer's tailnet as its own node;
  devices run Tailscale; split DNS for the configured names points at the
  node. Works on any network the device is on.
- LAN mode: the box needs a fixed LAN address and ports 53 and 443 on it.
  Devices use it as DNS (router DHCP or per device). Home Wi-Fi only.
- Both: outbound HTTPS to the media CDNs; no inbound ports from the
  internet.
