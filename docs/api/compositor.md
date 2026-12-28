# Compositor: workspaces and windows

`wm` and `windows` let a config work with any compositor. `hypr` gives what is specific to Hyprland, in more detail.
How to use all of them: [services](services.md).

## `wm`

Workspaces and the active window in Hyprland, Sway, niri, and any compositor with `ext-workspace-v1`, such as labwc.

```lua
window {
  name = "bar", each = "monitor", anchor = { "top", "left", "right" }, height = 30,
  view = function(monitor)
    local out = { gap = 4 }
    for _, w in ipairs(wm.workspaces) do
      if w.monitor == monitor.name then
        out[#out + 1] = button { key = tostring(w.id), text = w.name, opacity = w.visible and 1 or 0.6, on_click = function() wm.focus_workspace(w.id) end }
      end
    end
    return row { gap = 12, row(out), text { wm.window.title } }
  end,
}
```

| | |
| --- | --- |
| `kind` | `"hyprland"`, `"sway"`, `"niri"`, `"wayland"` if it is another one with the generic protocol, or `""`. |
| `workspaces` | `{ id, index, name, monitor, focused, visible, urgent, windows }`. `visible` is the one shown on its monitor, even if focus is on another, and `windows` is how many windows it has. In niri, workspaces without a name use their position, and `index` is their position on the monitor; in Hyprland `index` is the same as `id`; in the others it is 0. |
| `monitors` | `{ name, workspace, focused }`. `workspace` is the `id` of the one being shown. |
| `window` | `{ title, app }` of the active window; empty if there is none. |
| `focus_workspace(id)` | Switches to that workspace. With a text argument it goes by name (in niri, `"2"` is the position) and, in Hyprland and Sway, creates it if it does not exist. |
| `command(text)` | A command in the language of the compositor: what `hyprctl dispatch` or `swaymsg` take, and in niri an action in JSON. With `"wayland"` there is none. |

With the generic protocol there are things nobody says: `windows` is always 0, `focused` is the same as `visible`, and
if the monitors share the workspaces, each workspace appears once per monitor.

If one compositor runs inside another, the one that `XDG_CURRENT_DESKTOP` names wins.

## `windows`

The windows of other programs, in any compositor with `wlr-foreign-toplevel-management` (Hyprland, Sway, niri and
others).

```lua
window {
  name = "tasks",
  view = function()
    local out = { gap = 4 }
    for i, w in ipairs(windows.list) do
      out[i] = button { key = w.id, text = w.title, on_click = function() windows.focus(w.id) end, on_middle_click = function() windows.close(w.id) end }
    end
    return row(out)
  end,
}
```

| | |
| --- | --- |
| `available` | `false` if the compositor does not offer it. |
| `list` | `{ id, title, app, active, monitors, maximized, minimized, fullscreen, parent }`, in the order they were opened. `app` is the class, `monitors` a list of names, and `parent` the `id` of the window a dialog belongs to. Sway 1.12 leaves it empty while the window is on a workspace that is not shown. |
| `focus(id)`, `close(id)` | Gives it focus, or asks it to close. |
| `set_maximized(id, on)`, `set_minimized(id, on)`, `set_fullscreen(id, on)` | Asks the compositor, which may not listen: Sway, for example, only does full screen. |

## `hypr`

Hyprland only, through its two sockets.

```lua
button { text = hypr.window.title, on_click = function() hypr.dispatch("togglefloating") end }
```

| | |
| --- | --- |
| `available` | It is running and answered. |
| `monitors` | `{ name, x, y, width, height, scale, workspace, focused, fullscreen }`. `workspace` is the `id` of the one being shown, and `fullscreen` says there is a fullscreen window there. |
| `workspaces` | `{ id, name, monitor, windows, fullscreen }`, by `id`. |
| `windows` | All of them: `{ address, title, class, pid, workspace, workspace_name, monitor, x, y, width, height, floating, pinned, fullscreen, xwayland, focused }`. Hyprland does not report when one is moved or resized: the measurements are from the last event. |
| `window` | `{ title, class, address }` of the active one. |
| `active_workspace`, `focused_monitor` | The `id` of the workspace and the name of the focused monitor. |
| `urgent` | The `id`s of workspaces with a window that asks for attention. |
| `submap` | The key map in use, or `nil` if it has not changed yet. |
| `lua` | Its config is in Lua, and then its commands are too. |
| `dispatch(command)` | Like `hyprctl dispatch`: `"togglefloating"`, or with the config in Lua `"hl.dsp.focus({workspace = 3})"`. |
| `query(request, f)` | Sends the request as is to the socket (`"j/clients"`) and calls `f(text)`. |
| `on(event, f)` | Any event from [socket 2](https://wiki.hypr.land/IPC/), by its name: `f(data)`. |

## `sway`

Sway only, for what `wm` does not cover. It has its own connection, open only while something here is used, and Sway
is asked only for the events that are listened to.

```lua
sway.on("input", function(e) print(e.change, e.input.xkb_active_layout_name) end)
```

```lua
row { sway.mode ~= "default" and text { sway.mode } }
```

| | |
| --- | --- |
| `available` | It is running and answered. |
| `mode` | The mode of its keys: `"default"`, or the one that a `mode` command entered. |
| `command(text, f)` | What `swaymsg` takes. `f` is optional, and gets the results: `{ success, error }` for each command. |
| `query(request, f, text)` | Asks and calls `f(answer)`, already as a table: `"get_tree"`, `"get_inputs"`, `"get_outputs"` and the rest of what `swaymsg -t` knows. `text` is only for the ones that need it, like `"send_tick"`. |
| `on(event, f)` | `f(data)`, as a table: `"workspace"`, `"output"`, `"mode"`, `"window"`, `"binding"`, `"input"`, `"tick"`, `"shutdown"`, `"barconfig_update"` or `"bar_state_update"`. What each one brings is in `man 7 sway-ipc`. |
| `on("error", f)` | `f(message)`: it was asked for something that Sway does not have. |

## `niri`

niri only, for what `wm` does not cover. It is loaded only if the config names it, and connected while something reads it.

```lua
niri.on("WindowFocusChanged", function(e) print(e.id) end)
window { name = "overview", visible = function() return niri.overview end, view = function() return text { "Overview" } end }
```

| | |
| --- | --- |
| `available`, `overview` | It is running and answered, and whether its overview is open. |
| `action(name, args)` | One of its [actions](https://yalter.github.io/niri/niri_ipc/enum.Action.html): `niri.action("FocusColumnLeft")`, `niri.action("SwitchLayout", { layout = "Next" })`. |
| `query(name, f)` | Asks and calls `f(answer, error)`, already as a table: `"Outputs"`, `"Windows"`, `"KeyboardLayouts"`. |
| `output(name, action, f)` | Changes an output temporarily, like `niri msg output`: `"on"`, `"off"`, `{ scale = 1.25 }`, `{ mode = "1920x1200@60" }`, `{ mode = "auto" }`, `{ position = { x = 0, y = 0 } }` or `{ position = "auto" }`. Calls `f(ok, error)`. |
| `on(event, f)` | Any of its [events](https://yalter.github.io/niri/niri_ipc/enum.Event.html), by its name: `f(data)`. |
| `on("error", f)` | |
