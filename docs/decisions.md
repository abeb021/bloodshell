# Decisions

Each one says what was chosen, what was measured, and what is still to review.

## The parts of a view that change go in `component`

Blood's Lua VM is the main cost: in a 25-element bar with 10 changes per second, about 70% of the instructions
(callgrind) belong to the interpreter, not to drawing. Running the whole bar again cost 0.78% CPU; with the numbers and
the counter in `component`, 0.55%.

## Nodes are not copied

The constructors (`row`, `text`...) mark and return the same table the config wrote, and Blood flattens lists and skips
`false`/`nil` when converting. With that, that bar dropped from 0.55% to 0.51% CPU. The downside: the same table
cannot be used in two places in the tree.

## The windows share one sheet to draw on

Reading from shared memory to blend is slow, so drawing goes to memory of our own and is then copied to the buffer of
the window. Each window used to have a whole canvas for that. Now there is one sheet of 128 KB for all of them, and what
changed is drawn on it in bands. What a buffer is missing from previous frames is copied from the last buffer, which is
always whole. A band never cuts what is made on a layer of its own (turned or blurred), because each piece would make it
again. A test compares drawing in bands with drawing whole.

## The background is written, not mixed

Drawing a piece starts at the last opaque box that hides everything below it. Its inside is written directly, with no
clearing first and no mixing later. Opening the menus takes 12 % fewer instructions.

## Pixels are mixed by whole rows

Mixing a row used to look for repeated colors to save work. Doing the same operations on every pixel, without a single
condition, lets the compiler do eight at a time, and it is faster even where everything was the same color. The result
is identical bit by bit, and a test compares it with mixing one by one. Letters are still drawn pixel by pixel: they are
so narrow that doing them eight at a time was slower.

## What is large goes back to the system

Blood's runtime raises the size from which `malloc` asks the system for a block of its own to 32 MB. A screenshot takes
9 MB, so it went to the heap, and when it was freed it stayed there under whatever came later. bloodshell lowers the
limit to 256 KB (`bs_large_apart`). After using the region tool, its own memory goes from 34 to about 10 MB,
and opening menus costs the same.

## At rest it gives back what it is not using

Two seconds after starting, reloading or closing a menu, bloodshell collects Lua's garbage, leaves its lists with the
room they use, frees the spare buffers, closes the font files (what was drawn stays, and the next new text opens only its
own) and fontconfig's list of fonts (reading its cache again takes 5 ms), and returns the free pages of the heap and of the stack. It does it once each time. The
text of the config is not kept either: a number is enough to know if it changed.

Together with the way Lua keeps its functions, below, the pages of its own that the reference config writes, in the
container:

| | Before | Now |
|---|---|---|
| At rest | 4.2 MB | 3.0 MB |
| After opening all the menus | 6.8 MB | 4.1 MB |
| After choosing a region | 5.2 MB | 4.1 MB |

Startup takes the same, and CPU is the same or lower.

Later, three more things. Private memory, in headless Sway and drawing on the CPU:

- **The list where a line of text is shaped** goes back to its usual 5 KB. A text of 30 KB left 600 KB behind.
- **The icons that no window shows** go: 160 KB after a menu with 40 of them. They are made again when it opens, in 0.16 ms
  each, and the menu still shows in the same frame. What was made from more than 128 by 128 pixels stays, up to 1 MB as before:
  without six photos, their menu went from 16 to 70 ms.
- **The queue of Wayland events** starts from the beginning each time it is empty. It went around its 104 KB, so moving the
  pointer for a while left all of it written. With the paths of the fonts out of their fixed array, what is written of `.data`
  and `.bss` goes from 60 to 36 KB at rest, and from 160 to 36 KB after 3000 positions of the pointer.

## The size of an image is read from its beginning

Knowing how big an image was read the whole file. Now it reads 64 KB, and the rest only if it is not there. `image` wants all of
a WebP and the first piece of a PNG, so for those two the size is taken from its place in the header. With `image_size` and
images of 3840 by 2400 of 7 to 13 MB, the most memory that `check` takes goes from 26.6 to 16.5 MB with a JPEG, from 29.1 to 16.5
with a PNG and from 23.2 to 16.5 with a WebP. An image that is then drawn is still read whole to decode it.

## The size of the program

A release build has no symbols and no debug information already: `strip` takes 8 bytes off. They only appear with `--symbols`,
and then it takes 17.7 MB. What was tried, over 4,699,216 bytes:

| | Size | Cost |
|---|---|---|
| The Lua of the engine without comments or indentation | -26.2 KB | none: the same bytecode, with the same lines |
| `-Os` for the C | -15.4 KB | saving a screenshot takes 50% longer |
| `--opt s` | -1.06 MB | 8 to 15% more CPU cycles in `check` and `shot` |
| `--opt z` | -1.45 MB | 17 to 23% more |

Only the first one stays. Blood does not accept `-ffunction-sections` in `c_flags`.

## Lua's functions are kept in four lists

A config has over a thousand small functions, and each one had a list for its code, its constants, its captures and its
lines. The headers and the unused room of those lists took more than what was in them. Now all the functions share four
lists. Also: an instruction takes 8 bytes and not 12, the line is kept only where it changes, and a table with up to 8
entries is searched one by one, without the index that finds a key in a large one.

## What was tried and did not help

Measured in the container and left out: expanding the stack functions of Lua in place (1 %), computing the corners by rows
(nothing) and drawing letters eight pixels at a time (worse). `--lto=full` was here too, within the noise. With the Lua machine
of now it takes 4 to 7 % off the CPU and makes the program smaller, so it is on, for over twice the build time.

## Bare-metal Vulkan 1.1 is the default GPU renderer

OpenGL ES 3 on Mesa loads `libgallium` (54 MB) and `libLLVM` (148 MB), which pushed the everyday bar to ~55 MB PSS and
forced an `.Auto` mode that kept the driver unloaded for small windows.

`engine/csrc/gpu_vk.c` replaces OpenGL ES as the primary GPU backend with bare-metal Vulkan 1.1:

- **No `libgallium` or `libLLVM`**: `libvulkan_intel.so` (ANV) loads directly via `dlopen("libvulkan.so.1")` without a
  runtime GLSL compiler. Shaders are compiled ahead of time to stripped SPIR-V (`vk_shaders.h`), and a minimal inline ABI
  header (`vk_min.h`) avoids a `vulkan-headers` build dependency.
- **Tight GPU memory management**: `VK_KHR_push_descriptor` removes descriptor pools and sets (cards without it fall back
  to OpenGL ES 3). `atlas` (1 MB), `ramps` (64 KB), `dummy` (4 KB), the host ring and small images share a single 2 MB slab
  matching 2 MB huge-page BO granularity on Intel Xe / AMD. This cut `drm-resident-gtt` from 47.5 MB to **27.5 MB**
  (`28,160 KB`) with 0 KB leaked after opening and closing menus.
- **Low per-frame and startup overhead**: the Vulkan device opens on a background thread while the config loads (~9 ms
  faster first present). Vertices and uploads write directly into mapped memory without a second copy, integrated GPUs use
  `VK_EXT_host_image_copy` to skip staging copies where supported, barriers are batched, samplerless `texture2D` removes
  extra descriptors, and clears draw as boxes via a specialization constant (`EMPTY`).
- **Exact buffer age & damage**: tracking per-swapchain-image frame numbers gives exact buffer age on every driver, and
  `VK_KHR_incremental_present` forwards damage rectangles to the compositor.
- **No `.Auto` mode**: `bloodshell run` draws every window directly on the GPU from startup (falling back to OpenGL ES 3 if
  Vulkan or `VK_KHR_push_descriptor` is unavailable, and to CPU if there is no hardware GPU). `--cpu` never loads a graphics
  driver; `--gpu` also accepts a software driver for headless tests. At rest (`App.rest()`), `bs_gpu_rest()` reclaims
  finished trash, frees oversized transient buffers and trims clean mapped driver pages (`madvise(MADV_DONTNEED)`).

Measured on Intel Core Ultra 9 288V (Intel Arc, Hyprland, scale 1.25):

| Measure | bloodshell (Vulkan) | Quickshell OpenGL | Quickshell Vulkan |
| --- | ---: | ---: | ---: |
| Idle PSS | 6.96 MB | 104 MB | 104 MB |
| Idle driver PSS | 0.56 MB | — | — |
| Private memory at rest | 6.74 MB | 77.8 MB | 83.7 MB |
| Startup | 49.7 ms | 150 ms | 133 ms |
| Menu open (shortcut, median / p95) | 16.8 / 17.5 ms (24/24 in 1 frame) | 66.8 / 83.6 ms | 58.1 / 83.8 ms |
| Bar GPU, marking a region | 1.02% | 3.19% | 3.22% |
| Card GTT at rest | 27.5 MB | 20.4 MB | 104 MB |

## Hyprland workspace updates coalesce into one commit

`workspacev2` and `focusedmonv2` used to publish a predicted state immediately and then publish again ~1 ms later when
Hyprland's batch query (`[[BATCH]]j/monitors;j/workspaces;j/activewindow`) answered. Every workspace change triggered two
Wayland commits (20 commits/s at 10 changes/s) and empty workspaces took two frames (~24.8 ms) to settle.

Now `engine/svc/hypr.blood` waits ~1 ms for the in-flight query and publishes the active workspace, workspace list and window
title together in one commit (re-querying at most once if more events arrive during the query, and falling back to the
prediction on socket error). `engine/svc/wm.blood` skips republishing unchanged state. Workspace reaction dropped from
24.8 ms to **16.7 ms** (one 60 Hz frame), commits halved from 20 to **10.0 commits/s**, and combined CPU at 10 changes/s
went down. The [benchmarks](benchmarks.md#quickshell-comparison) have the current figures.

## Fast config reload and deferred toast shrinking

- **10 ms fast-path reload:** `RELOAD_WAIT` debounced every file change by 60 ms, putting reload at ~83 ms. Now
  `engine/app/config.blood` tries loading after 10 ms quiet if all watched files exist and end with a newline; if a file is
  half-written or fails to load, the error stays silent until the original 60 ms deadline. Config reload dropped from 83 ms
  to **37.6 ms** (2.3× faster than Quickshell OpenGL `87.6 ms` and 2.8× faster than Vulkan `104 ms`).
- **Deferred toast shrink:** a burst of 20 notifications resized the toast surface 35 times, rebuilding the Vulkan
  swapchain each time. On top-anchored GPU layer windows, shrinking now waits 300 ms of stillness (non-clickable transparent
  slack), cutting resizes from 35 to 8 and Hyprland's compositor instructions by ~45% (combined CPU `3.50%` vs Quickshell
  OpenGL `4.12%` and Vulkan `4.46%`). Disabled for `--cpu`, where shrinking immediately is slightly cheaper.

## Lua VM and CPU painter hotpaths

- **Lua VM (`vendor/lua`):** pre-sized table constructors with inline field names, direct field assignments without hidden
  locals, specialized lookup loops for names/numbers (probing `i - 1` first for integer keys), fused bytecode ops
  (`not`+jump, constant arithmetic, constant fields, `for in` step), zero-alloc metamethods/`tostring`, and in-place GC table
  compaction. Live bar updates execute **15–16% fewer instructions** (~8% fewer user cycles), Lua view builds execute **23%
  fewer instructions**, and idle Lua memory drops from 481 KB to **451 KB**.
- **CPU painter (`engine/ui/paint.blood`):** rounded corners sample only pixels on the curve and arcs skip their inner hole
  while avoiding `atan2` on the common path. `effects_heavy/paint` dropped from 74.8 ms to **67.7 ms** with byte-identical
  PNG output.

## Static wallpapers, idle reclaim, cold pages and hotpath cleanup

A desktop config with a `1920x1200` `layer = "background"` wallpaper, a bar and 15 closed menus kept ~9 MB of decoded CPU
pixels, ~41 MB of GPU GTT (a 3-image Vulkan swapchain plus a GPU texture for a 1-frame surface), 2.5 MB of `.ttf` font
mappings, 1.1 MB of `xkb_keymap`, and most of the binary faulted into RAM because `App.rest()` only ran once after startup
or window close.

- **Static background layers (`engine/app/window.blood`, `engine/ui/pictures.blood`, `engine/ui/film.blood`):** static
  `layer = "background"` surfaces paint once through `wl_shm` (unless `--gpu` is explicit). Once the compositor releases the
  buffer, `Window.slim()` frees it and drops `w.items`, letting `Pictures.rest()` evict the 9 MB CPU pixel buffer too. JPEG
  decoding now uses native DCT scaling (`image.jpeg_decode`), GIF frame drops forward their texture serials to
  `Painter.drop_picture()`, and tray icons cap at `256x256`.
- **Re-armed idle reclaim and allocator tuning (`engine/app/app.blood`, `engine/csrc/sys.c`, `engine/csrc/wl.c`, `engine/ui/text.blood`):**
  `App.rest_soon()` re-arms after fonts are actually opened or reopened, without pushing out a pending rest, and when
  keyboard focus leaves. `bs.text.Cache` caches font metrics and assembles tabular numeric strings from per-byte glyphs
  so 1-second clock ticks and memory readouts do not reopen the `.ttf` file.
  `bs_process_setup()` sets `M_ARENA_MAX = 1` and lowers `LARGE` to `256 KB` before threads start, `bs_forget_clean()` runs
  for both Vulkan and `--cpu` with `MADV_NOHUGEPAGE` + `MADV_DONTNEED`, and `bs_keyboard_rest()` drops `wl_keyboard` and
  `xkb_keymap` when no window holds keyboard focus.
- **Vulkan and binary layout (`engine/csrc/gpu_vk.c`, `tools/embed.py`, `engine/app/*.blood`):** `slabs[0]` maps its full
  `SLAB_SIZE` once (fixing overlapping ANV `VK_EXT_host_image_copy` VMAs), consecutive atlas-wrap split uploads batch into
  one render-pass split, `rpbi.renderArea` clamps to drawn quads, `oldSwapchain` passes on resize, and `opener` uses a
  256 KB stack. Embedded docs, `TYPES` and `FIRST` live in one raw-deflate block (`-141 KB` `.rodata`), cold CLI modules use
  `@cold`, and `QUEUE`/`MAX_ENV` drop to 512 (`-85 KB` `.bss`).
- **Lua VM, UI, D-Bus and services (`vendor/lua`, `engine/lua`, `engine/ui`, `engine/dbus`, `engine/svc`):** `collect_gc()`
  pre-sizes pools and skips global re-SipHashing on steady GC, `Vm` adds a 2 KB `field_hint` cache, `prelude.lua` clears
  `m.run` and `p.tree` after use, `extras.lua` splits `THEME` from `PALETTE`, `convert.blood` removes double `bg`/color
  parsing, `scene.blood` avoids temporary text `Vec<Item>` staging and double hashing in `seal()`, `paint.blood` restricts
  `round_corners()` to the four corners, D-Bus/WM/notes/media avoid cloning whole dictionaries per field lookup, and
  `Stream.shrink()` releases idle socket/bus buffers at rest.

Measured back-to-back on Intel Core Ultra 200V (Intel Arc, Hyprland, scale 1.25):

| Measure | Before | After | Delta |
| --- | ---: | ---: | ---: |
| Real desktop config (wallpaper + 15 menus, 12 s ticks) RSS | 35.68 MB | 9.48 MB | -73.4% |
| Real desktop config PSS / Private_Dirty | 21.26 / 18.06 MB | 8.12 / 4.60 MB | -61.8% / -74.5% |
| Real desktop config GPU GTT | 69.12 MB | 28.16 MB | -59.3% |
| `bench/mem.py` default (Vulkan) idle PSS / RSS | 8.43 / 10.68 MB | 5.82 / 7.04 MB | -30.9% / -34.1% |
| `bench/mem.py` `--cpu` after menus PSS / RSS | 6.95 / 17.06 MB | 3.65 / 4.64 MB | -47.5% / -72.8% |
| `bench/micro.py` `startup_check/check` / `large_tree/check` | 2.89 / 13.53 ms | 2.53 / 11.98 ms | -12.4% / -11.4% |
| `bench/micro.py` `effects_heavy/check` / `large_tree/paint` | 4.69 / 33.96 ms | 4.14 / 32.22 ms | -11.8% / -5.1% |

## What came before Vulkan

The card was drawn with OpenGL ES 3, which is now only the fallback. Loading Mesa and LLVM took the everyday bar from 20.6 to
50.7 MB and startup from 50 to 83 ms. So for a while the driver was loaded only for large windows, and the CPU painted the rest
into dma-bufs: 8.8 MB at rest, but 4.9% of a core instead of 3.6% while a menu fades. Vulkan takes less memory than that with
every window on the card, so the choice by size went away.

## A driver that draws in software is not used by itself

It is discarded unless `--gpu` asks for it, and the bar goes on with the CPU. Without a card in `/dev/dri` no driver is loaded:
finding out that way took 35 ms of startup and 10 MB in the container.

## What is covered is not cleared first

When the first draw is an opaque rectangle covering the damage, both painters can skip clearing it.
If it covers the entire buffer, the compositor also gets the opaque region in surface coordinates.
A rounded, clipped or translucent background still needs a clear wherever it leaves pixels uncovered.

## A slow sensor does not hold up the drawing

Reading the temperature of an NVMe drive asks the drive, and if it is saving power the read sleeps for about 48 ms. The
control center and the system menu turn on the sensors when they open, so the only thread lost three frames there, and
again every two seconds while they stayed open. That file is now read in a short-lived thread that answers through a pipe.
Until it arrives, the previous temperature stays. The other sensors take 1 ms together: a menu that opens again first shows
what they said last time, and reads them when the drive answers or on the next second. `/proc/PID/stat` of every process is
read in slices of 1 ms, starting 60 ms after the menu asks for the list.

With 2 seconds between openings, so the drive goes back to sleep, eight openings with a shortcut on the Intel Arc machine:

| | Median, before → after | Worst, before → after |
| --- | ---: | ---: |
| Control center | 41.5 → 33.4 ms | 128 → 49.4 ms |
| System | 41.4 → 33.3 ms | 86.1 → 34.4 ms |

## Opening the control center in one frame

What was left missed a frame at 60 Hz. After a couple of seconds idle the processor is at its lowest clock with cold caches,
and the same Lua that takes 0.6 ms in a loop takes between 4 and 9. So what counts is how many instructions there are, and what
happens before the window reaches the compositor:

- **The Lua machine** builds the menu in 0.26 ms instead of 0.63 in a loop, and 1.5 instead of 3.6 after a rest. Tables of up
  to eight entries have no hash index, calls use the arguments where they already are, and `pairs`, `type` and the like do not
  go through vectors. The [list of changes](../vendor/lua/README.md) is with the copy. Building with `--lto full` is part of it.
- **`bloodshell ipc`**, which is what a shortcut runs, starts in 3.8 ms instead of 8. It loaded FreeType, HarfBuzz, fontconfig and
  what they bring, without drawing anything. Now they are opened with `dlopen` when the first font is needed.
- **Garbage collection** ran just before sending the new window, 1 to 3 ms cold. Now it goes after drawing, and waits until a new
  window has shown its first frame.
- **The new window is sent before drawing the others.** The compositor's answer used to arrive 3 ms later, and now 0.5.

With 1.5 seconds between openings, with a shortcut, on the same machine:

| | Median, before → after | Openings in one frame, before → after |
| --- | ---: | ---: |
| Control center | 33.5 → 17.2 ms | 4 of 24 → 22 of 24 |
| System | 33.2 → 17.2 ms | 4 of 12 → 10 of 12 |

The ones that still take two frames are nearly always the first and the third since the bar started: the graphics driver takes 11
to 12 ms with what it draws for the first time.

## Graphs with `--gpu`

A moving graph used to build two images on the CPU and upload them every frame. Now each pair of samples describes
a strip of the line or its fill. The shader draws those strips with the other shapes. When only one sample changes,
both painters repaint just the neighboring segments.

For a 960×360 graph with 120 changing samples and a gradient, CPU time per frame went from 7.62 to 0.83 ms.
The process kept the GPU busy 1.29% of the time, down from 3.37%, and its resident GPU memory went from 63.8 to
15.9 MiB. Both builds delivered 247 frames in four seconds. These are medians of five runs per build, alternating
with `830db31`, on an Intel Arc in headless Sway at scale 1.25. The everyday bar showed little change in GPU use.

To compare two release binaries with the same graph, save the first as `build/before` and run the following after building the second.

```sh
BENCH_GPU=1 bench/lib/session.sh 1.25 python3 bench/graph.py build/before build/bloodshell
```

## A box that moves repaints only its edge

The changes come from comparing two draw lists. When a plain box or a frame changes only its place or its size, what both
have in common looks the same, so only the strips around it are repainted. Marking a region of a 1920x1200 screen, with
its four dark boxes, went from 64% to 4% of a core at 60 positions per second. A test compares 300 random changes
against drawing everything.

## A frame that only fades colors is not laid out again

With 10 workspace changes per second, callgrind counted 608 million instructions in 10 seconds. The layout was computed
twice per frame although only colors were moving, every blended pixel was a function call, and after each change Lua
walked every value of every service to know which ones were still being read. Now an animation says whether it changed a
size, a row of one color is mixed once, each service counts its readers, and what Hyprland answers is compared in Blood
before going to Lua. That leaves 466 million, 23% less. The captures of the whole config are the same as before.

## The everyday bar between updates

The compositor sets the width of an edge-to-edge bar with a fixed height. Measuring that width again only repeated
work. When the pointer changes a background, the window keeps its draw list and updates the affected fills with
their inherited opacity. A fill appearing or disappearing, a different text color or a change in geometry still
rebuilds the list.

A progress fill in a stack can change width independently of the label above it. Only the rounded end moves once
the fill is wide enough for both corners. When a passive fill moving linearly is the only animation, the window
can sleep until the next device pixel changes. A new event wakes it immediately. The
[benchmarks](benchmarks.md#quickshell-comparison) include both drawing backends.

## Effects are drawn on a layer the size of what is repainted

Gradients, shadows and turned text go first to a small canvas and from there to the window. Each pixel depends on its
position and not on the area requested, so partial repainting still gives the same as drawing everything; a test
compares them pixel by pixel. Whoever does not use them pays nothing: the everyday config stays at 4.0 MB private.

Only one corner of each size of a box's shadow is blurred, and the sides repeat it. Moving a 400x460 panel at 50 frames
per second goes from 3% to 10% CPU with a 24-pixel shadow; blurring it whole and dividing at each pixel, it was 23%.
A shadow that does not change costs nothing.

## Background blur is requested from the compositor

bloodshell does not see what is behind its windows. `ext-background-effect-v1`, which Hyprland 0.57 and niri 26.04
have, lets it ask for the blur with the exact shape of each box, without rules in the compositor's config.

## Hover and animations do not go through Lua

Hover colors, pressed state and transitions are resolved in Blood on the already converted tree. Moving the pointer or
advancing a frame does not run the config.

## `pkg/lua` is copied into `vendor/lua`

The 0.0.23 package does not record which line each instruction is on, and without that a config error cannot say where
it happened. The copy adds lines and file names to errors, and makes `error(message, level)` respect the level. It also
avoids repeated lookups on insertion and compares plain component properties and service values inside the VM.
The prelude falls back to Lua for metatables or deep nesting. It identifies a component by its function and slot
so garbage collection can move the function without invalidating the component.
The changes are listed in [the vendored package](../vendor/lua/README.md).

The copy is also faster. Calls and returns built a list of values to throw it away at once, each step of `pairs` was a
whole call, and every access to a table hashed its key with SipHash. A table key is already a number inside the machine,
so one multiplication with a random key is enough; the texts still use SipHash. With ten changes a second, the shell
executes a quarter fewer instructions, counting also the copies it no longer makes of the views.

## A new config does not inherit the previous `state`

On reload, a clean Lua VM is created. Passing the old state over would mean guessing which values still make sense
with the new code. What the services publish is kept, and the windows that still exist reuse their surface, so they do
not flicker. What has to survive is asked for by name: `keep` across a reload, and `persist` also on disk.

## Sound is read and changed with libpipewire

With two virtual outputs and a virtual microphone, 200 volume changes in a row:

| | Memory (PSS) | CPU per change | Data per change |
| --- | --- | --- | --- |
| `pw-dump --monitor` | 1.8 to 2.5 MB, in another process | 0.6 ms, plus reading the JSON | 12 KB |
| `csrc/audio.c` | 0.6 to 1.3 MB, in the same process | 0.4 ms with everything | nothing to parse |

A real card publishes much more than a virtual node, and `pw-dump` repeats the whole object on every change. Requests
also go through that connection. They went through `wpctl`, which takes about 7 ms each and comes with WirePlumber: whoever
uses another session manager had no volume. The volume of a card belongs to one of its routes and not to the node, so
`csrc/audio.c` looks at which one is in use.

PipeWire answers a change with the old value first if another one was on its way. So what was asked for stays on screen for up
to 400 ms, or until PipeWire says the same: a control that is dragged does not jump back.

## Sensors are searched for by what they say, not by their driver

The temperature of the processor came only from `coretemp` and `k10temp`, and the one of Wi-Fi only from `iwlwifi`: with any other
machine they were missing. Now every chip of `hwmon` and every thermal zone is listed once, when somebody reads them, and its
kind comes from the name of the chip and from its label. ARM boards have only thermal zones.

A graphics card that a laptop turned off is not read: opening one of its files wakes it, and it takes watts.

## Whoever is sitting at the machine changes its brightness through logind

`/sys/class/backlight` belongs to root, and `brightnessctl` comes with a rule for udev that not every system has. logind lets the
active session change it, without a program and without a group. Monitors on a cable do need permission for `/dev/i2c-*`:
nobody gives it from there, and `ddcutil` would need it too.

## The dates of the language come from the C library

It has the names for every language that is installed. They are read once, when the config starts, only if the language is not
plain English, and `time.format` uses them only with the marks that need them. Setting the locale of the whole process would
change how C writes numbers, which nothing here expects.

## The clipboard uses `wlr-data-control` and not `wl-clipboard`

`wl-paste --watch` is one more process all the time and another for each copied item, and `wl-copy` leaves one serving
the text. They take little memory (0.2 to 0.3 MB each), but with the protocol it is 100 lines of C, no process and one
dependency fewer. What was copied stays available when the menu closes, because bloodshell serves it; in exchange, if
bloodshell closes, the last thing copied from it is lost. `wlr-` is used and not `ext-data-control` because Hyprland,
niri and Sway 1.9 have it; the new one is missing in the last.

The history is the same: `cliphist` needs `wl-paste --watch`, a process for each copy and a database on disk, where
passwords stay too. Here an image goes to a file in `XDG_RUNTIME_DIR` and not to our memory, because `image` already draws
files and scales them down; decoded, one of a 4K screen would take 33 MB. The config receives only the beginning of each
text, since the whole list travels with each change. It is a part of the service, `clipboard.history`, so who only copies and
pastes keeps nothing.

## The outside click on a menu is caught on a transparent surface

Hyprland has its own request (`hyprland-focus-grab`). On Sway and niri, while a menu with keyboard focus is open, each
monitor has a one-pixel surface stretched behind it on the bar layer, without covering the bars that reserve space.
`xdg_popup.grab` would do the same without surfaces, but it is only valid with a click or key just received, and a menu
also opens through IPC.

## Round corners cut only where they are

`clip` with `radius` could draw everything inside on a layer and round it at the end, which is what Quickshell's
`ClippingRectangle` does. Here each drawing keeps the corners it touches, almost always none. Only those squares, of the
size of the radius, go through a layer; the rest is drawn as if there was no radius, and what does not touch a corner
is not even compared differently. The card gets the corners as one more number of the call, and starts another call only
when they change.

## An animated GIF is decoded once, if it is small

It is decoded as it plays, never all at once. If all its frames, at the size they are shown, fit in 4 MB, they are kept
and the file is let go; if not, only one is kept and each turn decodes it again. In the container, at 25 frames per
second and drawing on the CPU:

| | CPU | Images in memory |
| --- | --- | --- |
| 20 frames of 128 by 128, shown at 64 | 0.3 % | 0.3 MB |
| 20 frames of 128 by 128, as they are | 0.4 % | 1.3 MB |
| 60 frames of 480 by 480, shown at 200 | 3.3 % | 1.5 MB |

Each frame wakes up the program when it is its turn, and only if it was seen: with the window closed or covered, or with
the image scrolled out of view, nothing wakes up.

## A loop keeps nothing and does not count as moving

A node with `loop` takes its place from the clock, so there is no state to remember and the ones that are equal move
together. Between two steps the window sleeps: it is woken up by a timer, as an animated image is, and not by the
compositor at the rate of the screen. That is why it takes 30 steps per second and not 60 or 144. A
`spinner` of 18 pixels in a bar takes 0.3 % of the CPU in the container. With the screen off
the compositor does not ask for the frame that was drawn, and it stops there.

What turns in a `canvas` is not drawn and then turned: the ends of its lines and arcs are moved, and it is drawn as
usual. Only what has a gradient needs a layer.

## Square corners are round ones out of sight

`corners` did not add anything to the painters, on the CPU or on the graphics card. The box is made longer towards the
side of its square corners, and it is cut with its real edge. What is missing of the border there is a straight strip.

## The theme is resolved in the engine

A color with a name stays as text in the tree, and becomes a number when the nodes are built. Changing the theme builds
the trees again without running a view, and a badly written name can be reported with the node it is in.

## What not every config uses is loaded if it is named

`theme`, `mix`, `ring`, `calendar` and the others are Lua apart from the prelude. They are loaded if one of their names
appears in the config, on its own. With a config that does not use them, startup and memory of its own are the same as
before having them: 39.2 ms and 3.1 MB in the container. The program does grow, by
0.4 MB on disk.

## The theme of a wallpaper is made in Lua

Each color is given a tone, the L* of CIE, and 50 between two tones is always a contrast of more than 4.5: what goes on
top of what can be read with any image. The hue and how vivid it is come from OKLCH, that has no hue that turns another
one when it gets darker. The names are the ones of Material because there are hundreds of templates that use them.

## The web is reached with `curl`

Blood has TLS, but it says itself that nobody has reviewed it, and it would go in the same process that reads passwords
for polkit and the lock. `curl` is on every distribution, is kept up to date by it, and only costs something while
there is a request: a process of 5 ms and 0 bytes at rest. The options, which can carry a key, go through its input.

## A config is tried with the same code that draws it

`shot` does not imitate anything: the windows are measured, built and drawn by what the bar uses, and it only adds where a
compositor would put them. `tests/shot` compares the image with the one of Sway, also with a menu open. It does not
receive code from outside through the socket of the running bar: `--eval` only exists there, in a process of its own.

## The headers are copied into the package

Every distribution has the headers of FreeType or PipeWire somewhere else, and `pkg-config` knows where. Blood does not ask it,
only takes folders inside of the package, and hides `CPATH` from the C compiler. So `tools/env.sh` copies what `pkg-config`
names into `engine/csrc/system`, and again only when a version changes. With that the same source builds on Ubuntu, for ARM
and inside of Nix, where nothing is in `/usr/include`.

## The published binary is for any processor

Blood builds for processors of the last ten years (x86-64-v3) unless told otherwise, and on an older one the binary dies with an
illegal instruction. What is published uses `BLOOD_CPU=generic`: `shot` of `examples/drawing` takes 53.9 ms against 50.2, and of
`examples/full` 37.9 against 38.1. Who builds it for their own machine gets the other one.

It asks for glibc 2.34 and no more, from 2021. Building in an old container would do the same, but Blood would have to run there.
Only two functions asked for a newer one, and `engine/csrc/plain.h` calls them by their old name. `packaging/bundle.sh` stops if
one appears again. There is no static binary: the graphics drivers are loaded from the system, and they bring its libc.

## What the editor knows comes from the documentation

`bloodshell types` writes annotations for lua-language-server, and `tools/luatypes.py` makes them from the tables of `docs/api`:
there is no second list to keep up to date, and `tools/docs.py` already compares the first one with the engine. Most fields are
`any`. A property usually takes a number and also the name of a measure, and a type that is wrong once is worse than none;
the names, that is where most mistakes are, are all checked. It is 84 KB inside of the program, that nobody reads into memory until
it is asked for.

With this, the kit, D-Bus, the web and the rest of what was added for other machines, a bar that uses none of it
(`examples/minimal`, on the CPU, in the container) starts in the same 7 to 13 ms and has 1.6 MB of its own against 1.5. The part of the
program that is read from the disk, which the system can drop, goes from 6.0 to 6.7 MB.

## The opacity of a window is the compositor's

`opacity` on a node paints it again on every step. On a window it is one number sent to the compositor, and only the
function that gives it runs: not the view, nor the layout, nor the drawing. Fading a window of 800 by 600 on every
frame, in the container and on the CPU: 5.8 % with the node, 0.9 % with the window, and one frame drawn in all.

## The permission to take the focus is waited for

A program that opens needs its token in the environment from the start, so the request cannot be answered later without
keeping the launch waiting. It is asked for with a queue of its own and waited for: Sway answers in 0.1 ms. If a
compositor takes more than 50 ms, the program opens without it. Nothing is asked if nobody has clicked or typed in the
last 5 seconds: the compositor would refuse it.

## After a crash, the process replaces itself

Another process watching would take memory all the time to be useful almost never. Here there is only a signal handler:
it closes everything, lets a copy of itself write the report, and calls `execve` on its own binary. It is the same
process for whoever started it, and the programs it had opened are still its children. Blood does not use signals for its
own errors, like an index out of range: it calls `_exit(101)`, so the binary has its own `_exit`.

If the session was locked, the new one locks again. It only ever locks: what the old one knew, even a password half
typed, is erased first.

## With the screen locked, Lua does not see the password or unlock

The field is drawn wherever the config says, but the keys go from the compositor to a C memory page and from there to a
separate process that uses PAM. Lua receives the state and nothing else, so none of its errors can leak the password or
open the session. The downside: you cannot make a custom field that reacts to each letter.

The result is the exit code of that process and not a text. The first version read "SUCCESS" from the pipe, and any
program of the same user could write it through `/proc/PID/fd` and unlock.

It uses PAM's `login` service by default, which already exists everywhere. A config can pass `pam` to choose another
service, or `pam_dir` to read a service file with `pam_start_confdir` without installing anything in `/etc`. The
directory and service file must be owned by the user or root and not writable by group or others; symlinks are
followed and the target is checked. If something needed to check the password is missing, it does not lock, and it
warns: being locked out is worse.

## A spring is a formula, not steps

`ease = { spring = 32 }` is solved at each moment from where it was let go and at what speed, so it gives the same with
60 frames per second as with 144, and a frame that is lost does not change where it goes. What is sent somewhere else halfway
keeps its speed. Hyprland's critically damped springs were being imitated with a bezier, that starts from rest each time.

It ends when it has covered all but a thousandth of the way, and then the window sleeps as with any other curve. A spring
may go past the end, and what has a range (an opacity, a width, a color) is kept in it where it is used, not in the spring.

## What slides goes where the layout says, once

A node with `slide` used to compare its place with the one of the previous frame, so a list that scrolled, or a parent
that slid too, moved it twice. Now it knows the place inside its closest parent that slides or scrolls, and when a
width is on its way it is laid out one more time with everything at its final size. That second layout is only made if something in the
window has `slide` or `resize`, and only when its content changes.

## What leaves an open window is drawn by a ghost

`leave` keeps the nodes that are no longer in the view, outside the layout and below their siblings, until they
arrive. It has to be asked for: with `exit` alone everything would start to fade in configs that only thought of the window
closing. Windows without `leave` do not look for anything when they change.

## A window that folds changes size once

Every change of size is a new buffer, a trip to the compositor and, for a menu, a new place. With `resize` the surface
goes to its last size before growing, or after shrinking, and what moves is drawn inside, stuck to the side that does not
move. Opening and folding 100 pixels asks for two sizes and not one per frame; `tests/motion` counts them. A stack of
toasts waits the same way: it used to shrink at once and cut the ones on their way to their new place.

## What is scaled is drawn once

Scaling the letters on every frame would mean new glyphs at every size, and text that trembles. The node is drawn on a layer of its
own at its size, and only that picture is stretched; the layer is kept while its content does not change. With the
graphics card, a card of 400 by 520 with 48 texts takes 0.34 ms of processor per frame while it is scaled, and 0.54
while it is only moved. Drawing on the CPU it takes 7.5 ms at a scale of 1.25: it fits in a frame, but it is not for something that never stops.

## What all of this costs to who does not use it

Before and after, with configs that have none of it:

| | Before | After |
|---|---|---|
| `check` of an empty config (20 runs) | 2.65 ms | 2.69 ms |
| `check` of a large tree | 12.41 ms | 12.40 ms |
| Private memory written at rest, `bench/config` | 2,188 KB | 2,212 KB |
| Of that, Lua | 400 KB | 404 KB |
| CPU of a frame of a bar with 25 elements | 0.332 ms | 0.330 ms |
| Program | 4,676 KB | 4,735 KB |

The first two and the last but one are less than what changes from run to run.
