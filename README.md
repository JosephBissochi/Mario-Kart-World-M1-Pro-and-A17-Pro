# Mario Kart World — MacBook Pro M1 Pro & iPhone 15 Pro (A17 Pro)

Fork of [seedds/nxnative](https://github.com/seedds/nxnative) tuned for **one game only: Mario Kart World (v1.8.0, title ID `0400C3F00006E000`)**, on a **MacBook Pro M1 Pro** and an **iPhone 15 Pro (A17 Pro)**.

Nothing from any game is in this repository. You need your own legally dumped copy of the game. This fork is not affiliated with Nintendo, and it is not the official project. For other games, the original docs and support, use the upstream repository (original README: [docs/UPSTREAM_README.md](docs/UPSTREAM_README.md)).

## What this fork changes (branch `opt/mkw-m1pro`, which is this fork's default)

One commit on top of upstream `5b42b6d3` (22 files under `dm/`). In plain words:

- **Less memory use on iPhone:** the shader library is mapped from a file on disk instead of being held in RAM. In the iPhone test log: 452 MB file-backed, 0 memory-pressure warnings or criticals, 2.5–3.4 GB of headroom left.
- **Steadier frame pacing:** the iPhone held 30 fps with almost no dropped frames in the 300-frame windows of the test log.
- **Less CPU work per frame:** optimizations in how draw state, textures and descriptors are tracked, and in thread waiting and audio/file handling (`nvn_dirty.c`, `nvn_mtl.m`, `nvn_owner.*`, `hle_*.c`).
- **Sharper picture:** a present-pass shader change plus the `DM_PRESENT_UPSCALE=metalfx` setting (below) scale the 1080p image to the iPhone screen with MetalFX instead of plain bilinear filtering.
- **Tests:** the related unit tests under `dm/gfx/tests` and `dm/host/tests` were updated or extended. The host tests passed. In the gfx tests, `t_pkg_evict` failed once, then passed 83/83 on a re-run.

## Recommended settings

Use [`mkw-fork/env.iphone15pro.txt`](mkw-fork/env.iphone15pro.txt) as the iPhone `env.txt`. Why each line differs from a default setup:

| Setting | Why |
|---|---|
| `DM_OPMODE=0` | Handheld mode (1080p). `DM_OPMODE=1` is docked. |
| `DM_PRESENT_UPSCALE=metalfx` | Sharper image on the phone screen. |
| `DM_FRAMEGEN=0` | Frame generation added about 11–12 ms of GPU time per frame in our log. The phone then reached thermal state 2 after 89 s, and dropped most frames. |
| `DM_NVN_ANISO=4` | Less texture-filtering work than 16x, which also heats the GPU. |
| `DM_HDR=0` | HDR costs GPU bandwidth and display heat. |
| `DM_SHOW_FPS=1` | FPS counter on screen. Set it to 0 to hide it. |

Do not raise `DM_DISPLAY_RES` / use docked mode on the iPhone: the GPU was already using about 26–28 ms of the 33.3 ms budget at 1080p in an earlier log.

## MacBook Pro M1 Pro: what is optimized

Changes in this fork that apply to the Mac (macOS code paths in `dm/gfx/nvn/nvn_mtl.m`, `dm/host/`, `dm/gfx/msl/present.metal`):

- **Memory on 16 GB Macs:** macOS does not always send a memory-pressure signal while swap is still available (upstream issue #3689), so GPU memory could grow past the recommended working set. The Mac now checks the GPU working-set headroom regularly and frees idle uploaded textures before heavy swapping starts.
- **Fewer long stalls:** routine memory-pressure trims skip the slow full allocation walk (the code comment says it froze the submit thread for about 240 ms mid-race); the walk only runs on critical pressure or with `DM_MEM_CENSUS=1`.
- **Less CPU per frame:** guest-memory range checks use a lock-free bounding-box test instead of locking and looping over every pool; RomFS path lookups no longer hold the path lock while searching the file index.
- **Cheaper HDR / present shader:** the tone-mapping math in `present.metal` was simplified (`powr`, `log2`, and one scaling step instead of the ICtCp matrices; the code comment says the result is mathematically the same).
- **Strict frame cap:** `DM_FPS_STRICT=1` keeps the frame step from going above `DM_FPS_TARGET`, even in movies.
- **Per-game setting:** `draw_barriers game` was added to this game's profile (`dm/games/0400C3F00006E000/game.tsv`).

**Not measured here:** I did not keep Mac benchmark numbers in this repository, so no Mac fps figure is claimed. Use the log analyzer below on your own run.

### Mac settings

[`mkw-fork/env.macbook-m1pro-60fps.txt`](mkw-fork/env.macbook-m1pro-60fps.txt) is the 60 fps target (same as the script's `fluency` profile). The script [`scripts/run_mkw_m1pro.sh`](scripts/run_mkw_m1pro.sh) has three profiles (`fluency`, `stability`, `stability-fg`) and can write one to `env.txt` (`--apply-env`, with a backup) or analyze a log (`--analyze`: p50/p95 frame and GPU time, memory, shader compiles). Run it with `--help`.

## Heat

On the iPhone, a long session at 30 fps still warms the phone. With the older settings the log showed thermal state 1 at 267 s and state 2 at 397 s. With this settings file, the log from the broken run (frame generation on) is not a valid comparison; a clean log with `DM_FRAMEGEN=0` has not been captured yet. Lowering screen brightness helps.

## Reporting results

Send your `log.txt` (the game log) with your device and iOS/macOS version.

## Credits and license

All the underlying work is nxnative by seedds and its contributors, under the license in [LICENSE](LICENSE). This fork only adds the Mario Kart World tuning above.
