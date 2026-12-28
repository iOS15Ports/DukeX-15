# Native backend scan (2026-12-28)

Docs-only scan of the iOS15Ports emulator forks, ranking native-GPU /
de-transit (Vulkan -> MoltenVK -> Metal) opportunities. No code, build, or
behaviour change. Principles: native GPU backend first, lossless image
quality (no ASTC / lossy texture compression), iOS 15.x deployment target
must not rise, branch-test first, per-commit audit + owner review before
any merge. PS3 and Madeira are out of scope for this scan.

Survey method: `gh` CLI tree/API inspection of the public repositories.
Ranking: GPT (gpt-6.3-astra, reasoning high) via interactive Codex TUI,
given only the public survey below. Frame-time / power / memory gains are
unmeasured everywhere; person-hours are rough estimates, not commitments.

## Backend state observed

| Repo | Platform | Graphics path on iOS |
|---|---|---|
| ARMSX2-iOS15 | PS2 | Native Metal GS renderer (`pcsx2/GS/Renderers/Metal/`, `GSDeviceMTL.mm`, `*.metal`) |
| Hinoki | PSV (Vita3K core) | GL + Vulkan (~703 KB src) + native Metal (`vita3k/renderer/src/metal/*.mm` ~340 KB, dispatched as `Backend::Metal` under `VITA3K_HAS_METAL`); iOS default / completeness unknown |
| hitode-ios15 | VN runtime | Native Metal (`crates/adv-gpu/src/metal/`) + WGSL; low GPU pressure |
| nxnative-15 | Switch native port | Native Metal by design (`dm/gfx/metal/`, `dm/gfx/msl/*.metal`, NVN->Metal) |
| DukeX-15 | OG Xbox (xemu) | **Vulkan renderer via MoltenVK** into a native `CAMetalLayer` presenter (per `docs/ios-port/RENDERER.md`); NV2A pgraph backends are `vk/` (22 files, ~577 KB), `gl/`, `null/` — no native Metal pgraph |
| XeniOS-15 | Xbox 360 (Xenia) | Large native Metal backend (`src/xenia/gpu/metal/`) beside d3d12/vulkan; iOS 15.6 dev build currently failing (below) |
| SwanStation-15 | PS1 | Native Metal GPU (`src/core/gpu_metal.c`, `gpu_hw_metal.c`, `data/shaders/metal/`) |

## Ranking by de-transit benefit (GPT scan)

1. **DukeX-15 — highest.** The only confirmed Vulkan -> MoltenVK transit.
   A native Metal pgraph is the only way to remove it; the Swift presenter
   is already native and should not be rewritten. Difficulty extreme /
   risk high (shader semantics, texture/render-target coherence, sync,
   present handoff). Estimates: path audit 4-8 h; single-scene native
   prototype +80-160 h; multi-scene compatibility/regression 1,000-3,000+ h
   reserve, full parity unknown. Removing transit does not by itself
   guarantee fewer copies or higher fps.
2. **Hinoki — conditional.** Metal dispatch already exists. If iOS still
   selects Vulkan, reusing the existing Metal backend could de-transit at
   low cost; if Metal is already the default with no fallback, benefit is
   near zero. 8-16 h to verify build flags / default / runtime path,
   +16-40 h same-scene image and frame-time comparison.
3. **XeniOS-15 — unproven direct benefit.** Metal backend exists; first
   restore a verifiable iOS 15.6 build, then confirm the selected backend.
   Build repair is not itself de-transit. 2-8 h to find the first real
   error in run 52262975394; +4-8 h backend-selection check after green.
4. **ARMSX2-iOS15 / hitode-ios15 / nxnative-15 / SwanStation-15 — no clear
   increment.** Already native Metal; cross-platform Vulkan files do not
   prove iOS transit. 0 h new porting; optional 1-3 h each to confirm the
   iOS build's actual backend.

## XeniOS-15 first-build failure (observed, not diagnosed)

GitHub Actions run 52262975394 (2026-12-28, branch `dev`): "Build iOS ipa"
step failed with exit code 65 (xcodebuild) after ~39 min; earlier runs
52153858767 / 52149764173 also failed. Exit code 65 alone does not identify
the root cause and must not be attributed to the Metal backend. Next step
is reading the first compiler error from the failed log; no large change
is proposed here.

## Smallest safe first step (DukeX-15, 4-8 h, read-only)

Trace one frame: NV2A draw -> render-target write -> guest-output copy ->
swapchain present -> `CAMetalLayer`, recording resource ownership, formats,
sync points, and evidence per stage. Mark copy counts, wait times, and
resource-reuse feasibility as unknown until measured.

Prototype admission criteria, defined before any code: same iOS 15.x
device, same reproducible scene, current Vulkan path as baseline, lossless
frame capture with pixel-exact comparison, CPU/GPU frame time and copy
counts recorded. Any unexplained pixel difference stops expansion. If the
present copy is the main cost, evaluate that stage alone before committing
to a full port.

## This branch

`opt/native-backend-scan` off `ios15`, docs only. Any later prototype must
be explicitly opt-in and default-off, keep the Vulkan/MoltenVK path, use no
ASTC or other lossy compression, and not raise the minimum OS version
(current package MinOS 15.2). Merge only after branch verification,
per-commit audit, and owner review.
