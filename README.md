# OBS Mirror Effect Filter

A mirror / kaleidoscope video filter for [OBS Studio](https://obsproject.com/), written as a
single Lua script. No compiler, no build step, no native plugin to install — drop in one file
and it appears in the Filters list on any source.

Horizontal, vertical and quad folds with a mirror line you can move and rotate freely, radial and
triangle kaleidoscopes, mirror tiles and a tunnel fold — with built-in spin and drift, so it moves
on its own without keyframing anything.

## Install

1. Download `mirror-filter.lua` and keep it somewhere permanent — e.g. `%APPDATA%\obs-studio\scripts\`
   on Windows or `~/Library/Application Support/obs-studio/scripts/` on macOS. OBS loads the script
   from that path on every launch, so a file left in Downloads or a temp folder will silently stop
   working once it is cleaned up. On Windows, in PowerShell:

   ```powershell
   New-Item -ItemType Directory -Force "$env:APPDATA\obs-studio\scripts" | Out-Null
   gh release download -R om-i-god/obs-mirror-effect-filter-plugin -p mirror-filter.lua -D "$env:APPDATA\obs-studio\scripts" --clobber
   ```
2. In OBS: **Tools → Scripts → `+`** and select the file.
3. Right-click any source → **Filters → `+` → Mirror**.

Works on Windows (Direct3D) and macOS (OpenGL). Requires an OBS build with Lua scripting enabled
(the official builds have it). Nothing runs in the background — OBS loads the script and registers
the filter type on every launch.

Every push compiles the shader in the real OBS for Windows under Direct3D 11 on GitHub Actions and
renders every mode over a test pattern (`tools/effect_check.c`, which also builds against OBS.app on
macOS).

## Controls

The panel only shows the controls the current mode uses.

### Fold

| Control | Description |
| --- | --- |
| **Mode** | `Left to right` / `Right to left` fold across a vertical seam, `Top to bottom` / `Bottom to top` across a horizontal seam, `Quad` folds both axes at once. `Kaleidoscope` is a radial fold around the mirror point. `Mirror tile` repeats the whole frame in a grid, every other copy reflected. `Triangle kaleidoscope` is the classic three-mirror tube: a triangle of the source reflected across the entire frame. `Tunnel` folds the radius back at every ring, giving concentric reflections. |
| **Mirror X / Y** | Position of the fold line (or centre), as a percentage of the frame. Default 50 / 50. |
| **Angle** | Tilts the mirror line while the image stays upright. In the radial, tile, triangle and tunnel modes it rotates the whole pattern. |
| **Segments** | Wedge count for `Kaleidoscope`, 2–32. |
| **Wedges** | `Kaleidoscope` only. `Mirrored` reflects inside each wedge (snowflake); `Rotated` repeats the wedge without reflecting it (pinwheel). |
| **Tiles** | Copies across the frame height for `Mirror tile`; for `Triangle kaleidoscope`, triangle size as 1 / tiles of the frame height. |
| **Ring radius** | Ring spacing for `Tunnel`, as a percentage of the frame height. |
| **Seam softness** | Rounds the crease at each mirror line so the fold blends instead of forming a hard V. 0 is the original hard fold. Doesn't apply to `Rotated` wedges, whose seams are cuts rather than folds, or to the outer edges in `Triangle kaleidoscope`. |

### Source

These move what is sampled without moving the fold, so the same pattern shows a different part
of the picture.

| Control | Description |
| --- | --- |
| **Source zoom** | Magnifies (above 100%) or shrinks the source inside the fold. |
| **Source rotation** | Rotates the source inside the fold. In `Kaleidoscope` mode this is the counterpart to `Angle`: `Angle` turns the finished pattern, `Source rotation` changes what is in each wedge. |
| **Source offset X / Y** | Pans across the source. |

### Recursion

| Control | Description |
| --- | --- |
| **Recursion depth** | 1 is off. Each extra level mirrors both axes, twists, and expands the picture away from a fixed point before the mode's own fold — a kaleidoscopic IFS. 3–5 is usually plenty. |
| **Recursion scale** | Expansion per level. Above 1 multiplies detail; below 1 collapses toward the middle. |
| **Recursion twist** | Rotation per level, in degrees. |

### Motion

Motion runs in the filter, not in the settings: the sliders stay where you put them and nothing
is written to the scene collection while it animates.

| Control | Description |
| --- | --- |
| **Spin** | Adds to `Angle` continuously, in degrees per second. Negative spins the other way. |
| **Source spin** | Adds to `Source rotation` continuously. Spin and Source spin together give two independent motions. |
| **Pivot drift** | Moves the mirror point along a slow Lissajous path (Y runs at 1.5× the X rate), as a percentage of the frame. |
| **Drift rate** | Drift speed in cycles per second. |
| **Reset motion** | Snaps spin and drift back to their start. |

To sync motion to tempo, drive these settings from outside — e.g. the
[Move](https://obsproject.com/forum/resources/move.913/) plugin's *Move Value* filter or
obs-websocket — rather than through a hotkey. OBS script hotkeys are per script, not per filter,
so they can't tell two Mirror filters apart.

### Seams and edges

| Control | Description |
| --- | --- |
| **Seam line** | Draws the mirror lines on top, 0–20 px. 0 is off. |
| **Seam line colour** | Colour and opacity of the seam line. |
| **Outside frame** | What happens when a fold samples past the edge of the source. `Reflect` (default) folds the coordinate back in, so the frame can never go blank. `Stretch edge pixels` smears the edge outward. `Transparent` blanks those pixels. |

## How it works

The whole effect is a coordinate transform in the pixel shader — the source texture is never
modified, only sampled from somewhere else.

For each output pixel:

1. Move into aspect-corrected space centred on the mirror line, so a 45° line is genuinely 45°
   on a 16:9 frame rather than skewed.
2. Rotate by `-angle` so the mirror line lands on the vertical axis.
3. Recursion, if `depth` > 1: repeatedly mirror both axes, twist and expand.
4. Fold. The half-frame modes reflect one or both axes. `Kaleidoscope` wraps the polar angle into
   one wedge (and mirrors within it unless set to `Rotated`). `Mirror tile` runs both axes
   through a triangle wave, which is a fold repeated forever. `Triangle kaleidoscope` snaps to the
   nearest hexagon of six triangles in a hexagonal lattice, then folds those six onto one.
   `Tunnel` runs the radius through the same triangle wave. Every fold is built on one rounded
   `abs()`, which is how `Seam softness` applies everywhere.
5. Rotate back by `+angle` in the half-frame modes so the picture stays upright and only the
   mirror line is tilted. The other modes skip this — their vector is rebuilt from polar or
   lattice coordinates, which is why `Angle` becomes a rotation control there.
6. Apply the source transform: rotate, zoom, offset.
7. Resolve the coordinate against the **Outside frame** setting, then sample the source.
8. If `Seam line` is on, blend in the line using the distance to the nearest seam that each fold
   computed in step 4.

`Spin`, `Source spin` and `Pivot drift` are integrated in `info.video_tick` and added to the
uniforms in `info.video_render`.

The filter uses `OBS_NO_DIRECT_RENDERING`. This is required rather than incidental: the shader
reads texels far away from the one it is writing, so the source has to be flattened to a texture
first. Direct rendering would produce garbage on composite sources.

### Sizing the render target

`info.video_render` needs the dimensions of whatever it sits on top of, and getting this wrong
is the single easiest way to break an OBS filter. `obs_source_get_base_width()` is the obvious
call, but it returns **0 for async sources** — cameras (`dshow_input`), media files
(`ffmpeg_source`) and VLC sources. A filter that bails out on a zero size will emit a fully
transparent frame on exactly those sources while working perfectly on a scene, whose base size
is always the canvas.

`target_size()` therefore tries three things in order: `obs_source_get_base_width`, then
`obs_source_get_width`, then the canvas via `obs_get_video_info`.

## Extending it

Every control maps to one shader uniform. To add a parameter:

1. Add a `uniform` to the shader string.
2. Add its name to the `PARAMS` table. `info.create` fetches a handle for every name there and
   refuses to render if any is missing.
3. Set it with `gs_effect_set_float` / `gs_effect_set_int` in `info.video_render`.
4. Add the matching `obs_properties_add_*` in `info.get_properties`, a default in
   `info.get_defaults`, and a read in `info.update`. If it only matters in some modes, add it to
   `refresh_visibility`.

New modes are another `else if (mode == N)` branch in the shader: transform `p`, set `d` to the
distance to the nearest seam so the seam line works, and append the mode to the list in
`info.get_properties`. Keep existing mode numbers fixed — they are saved in scene collections.

The missing-handle check matters: a nil parameter handle throws partway through `video_render`,
between `process_filter_begin` and `process_filter_end`, which leaves the render target untouched
and emits a transparent frame — a confusing failure that looks like a black screen rather than an
error.

## Troubleshooting

If **Mirror** does not appear in the filter list, open **Tools → Scripts → Script Log**. A Lua
syntax error or a shader compile error will be reported there.

**The frame goes completely blank.** Two causes, both fixed in the current version:

- *Applied to a camera or media source.* See [Sizing the render target](#sizing-the-render-target)
  — async sources report a base size of 0 and older versions skipped rendering entirely.
- *Mirror X or Y dragged to an extreme.* With the old `Transparent outside frame` default, a
  fold near the edge pushed every sampled pixel outside the source, so the whole frame went
  transparent — and because the pivot is saved into the scene collection, it stayed that way
  across restarts. `Outside frame` now defaults to `Reflect`, which cannot blank.

**"Mirror: shader failed to compile" on macOS.** Older versions used HLSL-only syntax (a C-style
`(float)` cast and `fmod`) that OBS's OpenGL backend rejects. Update to the current version. The
underlying compiler error is written to the OBS log file (Help → Log Files), not the Script Log.

**The filter disappears after restarting OBS.** The script list is saved per scene collection, and
only when OBS exits cleanly. Check that the script is listed under Tools → Scripts for the active
collection and that its file still exists at the listed path.

**Quad mode looks like it only folds one way.** Check what you are pointing at. On a test
pattern made of vertical colour bars there is no vertical variation, so the horizontal fold
changes nothing visible — it is doing the work, the image just cannot show it. Aim at something
with detail on both axes.

**Note on logging.** Check both the Script Log window and the OBS log file on disk
(`%APPDATA%\obs-studio\logs` on Windows, `~/Library/Application Support/obs-studio/logs` on macOS).
Whether `obs.script_log()` messages reach the log file has varied between setups (OBS 32 on macOS
writes them as `[Lua: mirror-filter.lua] …`), but graphics errors such as shader compile failures
only ever appear in the log file. For detailed tracing, write to a file directly from the script.

## License

MIT — see [LICENSE](LICENSE).
