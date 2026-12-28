-- Prelude of bloodshell. It runs before the config and builds the Lua API.
-- Blood cannot store Lua functions: here each one gets a number, and Blood calls
-- __dispatch(number). This is also where it notes which data each window and component read, so
-- only the affected parts run again.

local setmetatable, rawget, rawset, type, pairs, ipairs, tostring, pcall, error =
  setmetatable, rawget, rawset, type, pairs, ipairs, tostring, pcall, error

-- Requests to Blood: they are collected during a call and handed over at the end with __flush.
local effects = {}
local function effect(e) effects[#effects + 1] = e end

---------------------------------------------------------------- reads and owners

-- An owner is something that runs again: a window or a component.
local owner = nil
local dirty, dirty_count = {}, 0
local handlers, next_handler = {}, 1
-- Services kept on, how many of their values somebody reads, and in which ones that has changed.
local services_used, readers, moved = {}, {}, {}
local function always(name) services_used[name], moved[name] = "always", true end

local function new_owner(run)
  return { run = run, cells = {}, ids = {}, used = 0, parts = {}, runs = 0 }
end

local function mark(o)
  if not dirty[o] and not o.dead then
    dirty[o], o.done = true, false
    dirty_count = dirty_count + 1
  end
end

local function read(cell)
  if owner and not cell.subs[owner] then
    cell.subs[owner] = true
    cell.count = cell.count + 1
    local name = cell.service
    if name and cell.count == 1 then readers[name], moved[name] = (readers[name] or 0) + 1, true end
    owner.cells[cell] = true
  end
end

local function forget(o)
  for cell in pairs(o.cells) do
    if cell.subs[o] then
      cell.subs[o] = nil
      cell.count = cell.count - 1
      local name = cell.service
      if name and cell.count == 0 then readers[name], moved[name] = readers[name] - 1, true end
    end
  end
  o.cells = {}
end

local function changed(cell)
  for o in pairs(cell.subs) do mark(o) end
end

local dead_parts = {}
local function kill(o)
  forget(o)
  o.dead = true
  if dirty[o] then dirty[o] = nil; dirty_count = dirty_count - 1 end
  -- The number is not reused: what is leaving the screen can still name it.
  for i = 1, #o.ids do handlers[o.ids[i]] = nil end
  if o.up then dead_parts[#dead_parts + 1] = o.id end
  for _, group in pairs(o.parts) do
    for _, p in pairs(group) do kill(p) end
  end
end

-- An owner's numbers are reused in order, so running it again does not use up new numbers.
local function handler(f)
  if not f then return nil end
  local o = owner
  if not o then
    local id = next_handler
    next_handler = id + 1
    handlers[id] = f
    return id
  end
  o.used = o.used + 1
  local id = o.ids[o.used]
  if not id then
    id = next_handler
    next_handler = id + 1
    o.ids[o.used] = id
  end
  handlers[id] = f
  return id
end

-- One that belongs to no view: it lasts until `release`.
local function outside(f)
  local before = owner
  owner = nil
  local id = f and handler(f) or 0
  owner = before
  return id
end

local function release(...)
  for _, id in ipairs { ... } do if id ~= 0 then handlers[id] = nil end end
end

local function execute(o, ...)
  forget(o)
  o.used = 0
  o.runs = o.runs + 1
  o.order, o.at = 0, 0
  local before = owner
  owner = o
  local ok, out = pcall(o.run, ...)
  owner = before
  -- On an error the previous output stays on screen, so its components have to stay alive.
  if not ok then error(out, 0) end
  for view, group in pairs(o.parts) do
    for slot, p in pairs(group) do
      if p.seen ~= o.runs then kill(p); group[slot] = nil end
    end
    if not next(group) then o.parts[view] = nil end
  end
  return out
end

-- An error in a view does not stop the others. What it read before failing is noted, so
-- it tries again when that changes.
local stuck
local function attempt(o, where, ...)
  local start = __clock()
  stuck = o
  local ok, out = pcall(execute, o, ...)
  stuck, o.done = nil, true
  o.ms = (o.ms or 0) + __clock() - start
  if ok then return out, true end
  effect { op = "error", message = tostring(out), window = where }
  return nil, false
end

-- watch(function() return audio.volume end, function(new, previous) ... end)
-- Runs the second function when what the first one returns changes, not at startup.
local same
function watch(get, f)
  local last, first = nil, true
  local o = new_owner(function()
    local v = get()
    if first or not same(v, last) then
      local was, run = last, not first
      last, first = v, false
      if run then
        local me = owner
        owner = nil
        local ok, e = pcall(f, v, was)
        owner = me
        if not ok then error(e, 0) end
      end
    end
  end)
  o.watcher = true
  mark(o)
  return { stop = function() kill(o) end }
end

---------------------------------------------------------------- state and services

local same_fields = __same_fields
__same_fields = nil
local function same_table(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  local equal = same_fields(a, b)
  if equal ~= nil then return equal end
  for k, v in pairs(a) do
    local other = b[k]
    if v ~= other and not same_table(v, other) then return false end
  end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

function same(a, b) return a == b or same_table(a, b) end

local function store(service)
  local values, cells = {}, {}
  local function cell(k)
    local c = cells[k]
    if not c then
      c = { subs = {}, count = 0, service = service }
      cells[k] = c
    end
    return c
  end
  local function set(k, v)
    if type(v) == "table" and values[k] == v or not same(values[k], v) then
      values[k] = v
      if cells[k] then changed(cells[k]) end
    end
  end
  return values, cells, cell, set
end

-- `hook` runs on every write, for what is stored.
local function make_state(init, hook)
  local values, _, cell, set = store(nil)
  for k, v in pairs(init or {}) do values[k] = v end
  return setmetatable({}, {
    __index = function(_, k) if owner then read(cell(k)) end; return values[k] end,
    __newindex = function(_, k, v) set(k, v); if hook then hook() end end,
  }), values
end
function state(init) return make_state(init) end

-- keep("name", { page = 1 }): a state that survives reading the config again, but not closing the program.
local keeps = {}
local function with(defaults, saved)
  local out = {}
  for k, v in pairs(defaults or {}) do out[k] = v end
  for k, v in pairs(type(saved) == "table" and saved or {}) do out[k] = v end
  return out
end
function keep(name, defaults)
  local s, values = make_state(with(defaults, __kept and __kept[name]))
  keeps[name] = values
  return s
end

-- persist("name", { volume = 50 }): a state that is stored in a file, and starts as it was left.
local persists = {}
function persist(name, defaults)
  local path = name:sub(1, 1) == "/" and name or paths.state .. "/" .. name .. ".json"
  local p = { path = path, last = -1000 }
  local s
  s, p.values = make_state(with(defaults, json.decode(__read(path) or "")), function()
    if p.wait then return end
    -- What a function changes at once is written once, and what changes all the time, twice per second.
    p.wait = timer(math.max(1, 500 - (__clock() - p.last)), function()
      p.wait, p.last = nil, __clock()
      effect { op = "file_write", path = path, text = __json_text(p.values), whole = true }
    end)
  end)
  persists[#persists + 1] = p
  return s
end
function __leave()
  local files = {}
  for _, p in ipairs(persists) do if p.wait then files[#files + 1] = { path = p.path, text = __json_text(p.values) } end end
  return { kept = keeps, files = files }
end

-- A service lives in Blood. Reading a value inside a view or a `watch` starts it; when
-- nobody else reads it, it stops. `methods` are the requests it accepts.
local services, methods_of = {}, {}
local function native(name, methods, defaults)
  local values, cells, cell, set = store(name)
  for k, v in pairs(defaults or {}) do values[k] = v end
  local known, events, heard, kept = {}, {}, 0, false
  services[name] = { values = values, cells = cells, set = set, events = events }
  for _, m in ipairs(methods or {}) do
    -- A function among the arguments receives the answer, only once.
    known[m] = function(...)
      local args = { ... }
      for i, a in pairs(args) do if type(a) == "function" then args[i] = __once(a) end end
      effect { op = "call", service = name, method = m, args = args }
    end
  end
  -- on("event", f): while someone is listening, the service does not stop. It returns something with stop().
  function known.on(event, f)
    local all = { unpack(events[event] or {}) }
    all[#all + 1] = f
    events[event] = all
    heard = heard + 1
    always(name)
    return { stop = function()
      if not f then return end
      local rest = {}
      for _, g in ipairs(events[event]) do if g ~= f then rest[#rest + 1] = g end end
      events[event], f, heard = rest, nil, heard - 1
      if heard == 0 and not kept then services_used[name], moved[name] = nil, true end
    end }
  end
  -- To use it outside a view without it turning off.
  function known.keep() kept = true; always(name) end
  methods_of[name] = known
  return setmetatable({}, {
    __index = function(_, k)
      local m = known[k]
      if m then return m end
      if owner then read(cell(k)) end
      return values[k]
    end,
    __newindex = function(_, k) error(name .. "." .. tostring(k) .. " is read-only", 2) end,
  })
end
__effect = effect

-- Milliseconds of a number, or of a text such as "30s", "10m" or "2h".
local SPAN = { ms = 1, s = 1000, m = 60000, h = 3600000, d = 86400000 }
local function span(v)
  if type(v) ~= "string" then return v end
  local n, unit = v:match("^([%d.]+)(%a+)$")
  if not n or not SPAN[unit] then error("'" .. v .. "' is not a time: it is written \"30s\", \"10m\" or \"2h\"", 3) end
  return tonumber(n) * SPAN[unit]
end

-- service { name, defaults = { temp = 0 }, every = "10m", run = f(self), start = f(self), stop = f(self), methods = { ... } }
-- One written in Lua, that behaves like the ones of the engine: it starts when somebody reads it and stops when nobody
-- does. Only its own functions can write in it, through `self`.
local own, next_own = {}, 1
local function own_service(spec)
  local name = spec.name or "service " .. next_own
  next_own = next_own + 1
  if services[name] then error("there is already a service called '" .. name .. "'", 3) end
  local out = native(name, nil, spec.defaults)
  local s, known = services[name], methods_of[name]
  -- `loose`: its fields are not known from the start.
  s.loose = spec.loose
  local self = setmetatable({}, {
    __index = function(_, k) local v = s.values[k]; if v == nil then v = known[k] end; return v end,
    __newindex = function(_, k, v) s.set(k, v) end,
  })
  function known.emit(event, ...) __event(name, event, ...) end
  local again
  local function guard(f)
    if not f then return end
    local ok, e = pcall(f, self)
    if not ok then effect { op = "error", message = tostring(e), window = name } end
  end
  function known.refresh() guard(spec.run) end
  for k, f in pairs(spec.methods or {}) do known[k] = function(...) return f(self, ...) end end
  own[name] = function(on)
    if on then
      guard(spec.start)
      guard(spec.run)
      if spec.every and spec.run then again = timer { every = spec.every, run = known.refresh } end
    else
      if again then again:stop(); again = nil end
      guard(spec.stop)
    end
  end
  return out, self
end
function service(spec) return (own_service(spec)) end

---------------------------------------------------------------- nodes

local EVENTS = {
  on_click = true, on_right_click = true, on_middle_click = true, on_wheel = true, on_hover = true,
  on_expire = true, on_drag = true, on_move = true, on_change = true, on_submit = true, on_scroll = true,
}

-- styles { card = { bg = "surface", radius = 12 } } gives a name to a group of properties. A node wears one with
-- `style = "card"`, or several with `style = { "card", "hot" }`: what it says itself wins, and then the last one.
local looks = state {}
function styles(t) for k, v in pairs(t) do looks[k] = v end end
local function dress(n)
  local names, depth = n.style, 0
  n.style = nil
  local function wear(name)
    local s = type(name) == "table" and name or looks[name]
    depth = depth + 1
    -- One that does not exist stays written: the engine reports it with its place.
    if not s or depth > 20 then n.style = name; return end
    for k, v in pairs(s) do if n[k] == nil and k ~= "style" then n[k] = v end end
    if s.style then wear(s.style) end
  end
  if type(names) == "table" and names[1] then for i = #names, 1, -1 do wear(names[i]) end else wear(names) end
end

-- The node is the same table the config wrote: copying it cost more than walking it. Blood
-- takes the children as they come, with gaps (cond and node), nested lists and texts.
local next_function = __next_function
__next_function = nil
local function node(kind)
  return function(n)
    if type(n) ~= "table" then return { t = kind, n } end
    n.t = kind
    if n.style then dress(n) end
    for k, v in next_function, n do
      if EVENTS[k] then n[k] = handler(v) end
    end
    return n
  end
end

row, col, stack, grid, scroll = node("row"), node("col"), node("stack"), node("grid"), node("scroll")
text, image, graph, input, canvas = node("text"), node("image"), node("graph"), node("input"), node("canvas")

function spacer(size)
  if type(size) == "number" then return { t = "row", w = size, h = size } end
  return { t = "row", grow = 1 }
end

function bar_layout(n)
  if n.style then dress(n) end
  n.t = "bar"
  local empty = { t = "row" }
  n[1], n[2], n[3] = n.left or empty, n.center or empty, n.right or empty
  n.left, n.center, n.right = nil, nil, nil
  return n
end

-- A box with text or children that handles clicks.
local plain_row = row
function button(n)
  if n.style then dress(n) end
  n.cursor = n.cursor or "pointer"
  n.justify = n.justify or "center"
  if n.text ~= nil then
    n[#n + 1] = { t = "text", n.text, color = n.color, size = n.size, weight = n.weight, font = n.font }
    n.text = nil
  end
  return plain_row(n)
end

local function pick(n, k, default)
  local v = n[k]
  n[k] = nil
  if v == nil then return default end
  return v
end
local function unit(v) return v ~= v and 0 or v < 0 and 0 or v > 1 and 1 or v end
-- The color of a widget that was not given one: the name if the theme has it, and otherwise what goes with any.
local function tone(name, other)
  local names = __inner.names
  return names and names[name:match("^[%w_]+")] and name or other
end

-- An icon from a symbol font, centered in a square so it does not move its neighbors.
function icon(n)
  if type(n) ~= "table" then n = { n } end
  if n.style then dress(n) end
  local size = n.size or 14
  n.text_align = n.text_align or "center"
  n.w = n.w or math.ceil(size * 1.3)
  n.size = size
  return text(n)
end

-- meter { value = 0..1, color, track, h, radius, vertical }: a progress bar.
function meter(n)
  if n.style then dress(n) end
  local value, vertical = unit(pick(n, "value", 0)), pick(n, "vertical")
  local fill = { t = "row", bg = pick(n, "color", tone("accent", "#ffffff")), radius = n.radius, animate = n.animate }
  if vertical then fill.w_frac, fill.h_frac = 1, value else fill.w_frac = value end
  n.bg = pick(n, "track", n.bg or tone("line"))
  n.h = n.h or (not vertical and 6 or nil)
  n[#n + 1] = fill
  return stack(n)
end

-- slider { value = 0..1, on_change = f(value), on_done = f(value), step, color, track, h, knob }
-- Handles drag and wheel. Its own content (icon, text) goes above the fill.
function slider(n)
  if n.style then dress(n) end
  local value, step = unit(pick(n, "value", 0)), pick(n, "step", 0.05)
  local change, done = pick(n, "on_change"), pick(n, "on_done")
  local knob, color = pick(n, "knob"), pick(n, "color", tone("accent", "#ffffff"))
  local snap = pick(n, "snap")
  n.bg = pick(n, "track", n.bg or tone("line"))
  n.h = n.h or 20
  n.cursor = n.cursor or "pointer"
  local function round(v) if snap then v = math.floor(v / snap + 0.5) * snap end; return unit(v) end
  n.on_drag = n.on_drag or function(x, _, stage)
    if stage == "end" then if done then done(round(x)) end elseif change then change(round(x)) end
  end
  n.on_wheel = n.on_wheel or function(dy)
    local v = round(value - dy * step)
    if change then change(v) end
    if done then done(v) end
  end
  table.insert(n, 1, { t = "row", bg = color, w_frac = value, h_frac = 1, radius = n.radius, animate = pick(n, "fill_animate"),
    justify = "end", knob and { t = "row", w = knob, h = n.h, bg = pick(n, "knob_color", "#ffffff"), radius = n.radius } or nil })
  n.knob_color = nil
  return stack(n)
end

-- switch { on = true, on_toggle = f(new), w, h, color, track, knob_color }
function switch(n)
  if n.style then dress(n) end
  local on, toggle = pick(n, "on"), pick(n, "on_toggle")
  local w, h = n.w or 34, n.h or 18
  local color, track, dot = pick(n, "color", tone("accent", "#a9b665")), pick(n, "track", tone("line", "#504945")), pick(n, "knob_color", on and tone("on_accent", "#ffffff") or tone("ink", "#ffffff"))
  local ms, side = n.animate or 120, h - 6
  n.w, n.h, n.animate = w, h, ms
  n.bg = on and color or track
  n.radius = n.radius or h / 2
  n.pad_left = 3
  n.align = "center"
  n.cursor = n.cursor or "pointer"
  if toggle and not n.on_click then n.on_click = function() toggle(not on) end end
  n[#n + 1] = { t = "row", w = side, h = side, radius = n.radius - 3 > 0 and n.radius - 3 or 0, bg = dot, x = on and w - side - 6 or 0, animate = ms }
  return row(n)
end


-- preview { monitor = "HDMI-A-1", w = 240 } or preview { window = windows.active.id }: what is shown there, live.
function preview(n)
  local window, monitor = pick(n, "window"), pick(n, "monitor", "")
  n.src = "live:" .. pick(n, "fps", 10) .. ":" .. (window and "window:" .. window or "monitor:" .. monitor)
  return image(n)
end

-- defaults { font = "...", size = 14, color = "#ffffff" }: what applies to all text that does not set
-- its own. Called once, at the start of the config.
local base
function defaults(t) base = t end

---------------------------------------------------------------- components

local parts, next_part = {}, 1
local changed_parts, round = {}, 0

local function run_part(p)
  p.round = round
  p.tree = execute(p, p.props) or {}
  changed_parts[p.id] = p
end

-- Wraps a view so it runs again by itself when something it read changes.
function component(view)
  return function(props)
    if props == nil then props = {} end
    local up = owner
    if not up then error("a component is used inside the view of a window", 2) end
    up.order = up.order + 1
    local key = type(props) == "table" and props.key
    -- Index by the function itself. Its printed address can change during collection.
    local group = up.parts[view]
    if not group then group = {}; up.parts[view] = group end
    local slot = tostring(key or up.order)
    local p = group[slot]
    -- Two with the same key in the same view cannot share a place.
    if p and p.seen == up.runs then
      slot = slot .. ":" .. up.order
      p = group[slot]
    end
    if not p then
      p = new_owner(view)
      p.id = next_part
      next_part = next_part + 1
      p.up = up
      group[slot] = p
      p.props = props
      run_part(p)
    elseif dirty[p] or not same(p.props, props) then
      if dirty[p] then dirty[p] = nil; dirty_count = dirty_count - 1 end
      p.props = props
      run_part(p)
    end
    p.seen = up.runs
    return { t = "part", id = p.id, key = key or nil }
  end
end

-- A value that belongs to this instance and survives the view running again:
-- local open = remember(function() return state { on = false } end)
function remember(init)
  local o = owner
  if not o then error("remember is used inside a view", 2) end
  o.kept, o.at = o.kept or {}, o.at + 1
  local slot = o.kept[o.at]
  if not slot then
    slot = { init() }
    o.kept[o.at] = slot
  end
  return slot[1]
end

-- list { items = {...}, row = 32, h = 300, render = f(item, i), gap = 4, selected = i }
-- Virtualized: it builds only the rows that are visible, so each one measures `row` high; it can be a
-- function(item, i) if they are not all equal. `selected` is kept in view.
list = component(function(p)
  local m = remember(function() return { first = 0, moved = state { n = 0 } } end)
  local _ = m.moved.n
  local n, gap, tall = #p.items, p.gap or 0, p.row
  -- top[i] is where row i starts; top[n + 1], the end counting one extra gap.
  local top, least = { 0 }, nil
  for i = 1, n do
    local h = type(tall) == "function" and tall(p.items[i], i) or tall
    top[i + 1] = top[i] + h + gap
    if not least or h < least then least = h end
  end
  local step = (least or 1) + gap
  local out = {
    h = math.min(p.h, math.max(top[n + 1] - gap, 0)), w = p.w, grow = p.grow, scroll_step = step,
    on_scroll = function(y) m.first = math.floor(y / step) * step; m.moved.n = m.moved.n + 1 end,
    reveal = p.selected and top[p.selected + 1] and { top[p.selected], top[p.selected + 1] - top[p.selected] - gap } or nil,
  }
  -- While the scroll does not cross a multiple of `step`, it does not run again: it builds
  -- a row further down.
  local from = m.first
  -- The engine only runs up to the chosen one when it changes: the same math is done here.
  local at = out.reveal and out.reveal[1]
  if at and at ~= m.at then from = math.min(math.max(from, at + out.reveal[2] - p.h), at) end
  from = math.max(math.min(from, top[n + 1] - gap - p.h), 0)
  m.at, m.first = at, math.floor(from / step) * step
  local first = 1
  while first < n and top[first + 1] <= from do first = first + 1 end
  out[1] = { t = "row", h = top[first] or 0 }
  local last = first
  for i = first, n do
    if top[i] > from + p.h + step then break end
    local item = p.items[i]
    out[#out + 1] = { t = "col", key = type(item) == "table" and (item.key or item.id) or i, h = top[i + 1] - top[i] - (i == n and gap or 0),
      pad_bottom = i < n and gap or 0, p.render(item, i) }
    last = i
  end
  if last < n then out[#out + 1] = { t = "row", h = top[n + 1] - gap - top[last + 1] } end
  return scroll(out)
end)

---------------------------------------------------------------- windows

local declared, screens = {}, {}
local shown = {}
-- monitors.list: the ones plugged in, for the views that show all of them.
local plugged = state { list = {} }
monitors = setmetatable({}, {
  __index = function(_, k) if k == "list" then return plugged.list end end,
  __newindex = function(_, k) error("monitors." .. tostring(k) .. " is read-only", 2) end,
})

local function declare(kind, spec)
  spec.kind = kind
  spec.index = #declared + 1
  declared[#declared + 1] = spec
  return spec
end
function window(spec) return declare("window", spec) end
function popup(spec) return declare("popup", spec) end
function overlay(spec)
  spec.layer = spec.layer or "overlay"
  return declare("window", spec)
end

-- app_window { name, title, width, height, view = f(self), ... }: a normal window, that the compositor places and
-- decorates like any program's. It returns `self`: how it is now, and what can be asked of it. Without `visible`,
-- it starts closed and self:show() opens it.
local app_methods, app_states = {}, {}
function app_window(spec)
  local now = state { focused = false, maximized = false, fullscreen = false, width = 0, height = 0, open = false }
  if spec.name and spec.visible == nil then
    -- One that is open stays open when the config is read again.
    local before = keep("app_window:" .. spec.name, { open = false })
    now.open = before.open
    watch(function() return now.open end, function(on) before.open = on end)
  end
  local self = setmetatable({}, { __index = function(_, k) return app_methods[k] or now[k] end,
    __newindex = function(_, k) error("app_window." .. tostring(k) .. " is read-only", 2) end })
  if spec.visible == nil then
    local asked = spec.on_close
    spec.visible = function() return now.open end
    spec.on_close = function() now.open = false; if asked then asked() end end
  end
  local view = spec.view
  spec.view = function() return view(self) end
  declare("app", spec)
  app_states[self], app_states[spec.index .. "@"] = spec, now
  if type(spec.title) == "function" then watch(spec.title, function(t) effect { op = "app", window = spec.index .. "@", what = "title", value = t } end) end
  return self
end
local function ask_app(self, what, value) effect { op = "app", window = app_states[self].index .. "@", what = what, value = value } end
function app_methods:show() app_states[app_states[self].index .. "@"].open = true end
function app_methods:hide() app_states[app_states[self].index .. "@"].open = false end
function app_methods:set_maximized(on) ask_app(self, "maximized", on and true or false) end
function app_methods:set_fullscreen(on) ask_app(self, "fullscreen", on and true or false) end
function app_methods:minimize() ask_app(self, "minimize") end
-- They follow the pointer until it is released: they go inside `on_drag`.
function app_methods:move() ask_app(self, "move") end
function app_methods:resize(edge) ask_app(self, "resize", edge) end
function __app(id, values) for k, v in pairs(values) do app_states[id][k] = v end end

-- Width and height of an image file, or 0, 0 if it cannot be read.
local sizes = {}
function image_size(path)
  local s = sizes[path]
  if not s then
    local w, h = __image_size(path)
    s = { w, h }
    if w > 0 then sizes[path] = s end
  end
  return s[1], s[2]
end

-- toast_stack { name, each, anchor, margin, width, gap, ms, items = f(monitor), render = f(item, close) }
-- A stack of toasts. `items` gives the list to show, each one with `id`. New ones come in from the
-- side, the ones leaving slide out, and the rest rearrange. `visible` works as it does for `window`.
function toast_stack(spec)
  local ms, slide = spec.ms or 200, spec.slide or 24
  local items, render, visible = spec.items, spec.render, spec.visible
  -- An item that is no longer in the list stays drawn until it finishes leaving.
  local live = {}
  spec.anchor, spec.items, spec.render = spec.anchor or { "top", "right" }, nil, nil
  local function sync(m)
    local on = not visible or visible(m)
    local s = live[m.name]
    if not s then s = { shown = {}, tick = state { n = 0 } }; live[m.name] = s end
    local n = s.tick.n
    local now, seen, out = on and items(m) or {}, {}, {}
    for _, item in ipairs(now) do seen[item.id] = true end
    -- The ones leaving keep the place they had.
    local at = 1
    for _, old in ipairs(s.shown) do
      if seen[old.item.id] then
        while now[at] and now[at].id ~= old.item.id do out[#out + 1] = { item = now[at] }; at = at + 1 end
        if now[at] then out[#out + 1] = { item = now[at] }; at = at + 1 end
      elseif not old.gone then
        if on then
          old.leaving = true
          out[#out + 1] = old
          if not old.timer then old.timer = timer(ms, function() old.gone = true; s.tick.n = s.tick.n + 1 end) end
        end
      end
    end
    while now[at] do out[#out + 1] = { item = now[at] }; at = at + 1 end
    s.shown = out
    return out, n
  end
  local card = component(function(p) return render(p.item, p.monitor) end)
  spec.visible = function(m) return #sync(m) > 0 end
  spec.view = function(m)
    local out = { gap = spec.gap or 6 }
    for _, e in ipairs(sync(m)) do
      out[#out + 1] = {
        t = "col", key = tostring(e.item.id), animate = ms, slide = ms, enter = { opacity = 0, x = slide },
        opacity = e.leaving and 0 or 1, x = e.leaving and slide + 8 or 0, ease = e.leaving and "in" or "out",
        card { key = e.item.id, item = e.item, monitor = m },
      }
    end
    return col(out)
  end
  return declare("window", spec)
end

local PLAIN = { string = true, number = true, boolean = true }

-- One instance per window and monitor. `visible` can be a function: it is followed too.
local function sync_windows()
  local want = {}
  for _, spec in ipairs(declared) do
    -- A normal window belongs to no monitor.
    if spec.kind == "app" then want[spec.index .. "@"] = { spec = spec, monitor = { name = "" } } end
    for i, m in ipairs(spec.kind == "app" and {} or screens) do
      if spec.each == "monitor" or spec.monitor == m.name or not spec.monitor and i == 1 then
        want[(spec.kind == "lock" and "!lock" or spec.index) .. "@" .. m.name] = { spec = spec, monitor = m }
      end
    end
  end
  for id, w in pairs(shown) do
    if not want[id] then
      kill(w.gate); kill(w.view)
      if w.fade then kill(w.fade) end
      shown[id] = nil
      effect { op = "hide", window = id }
    end
  end
  for id, w in pairs(want) do
    local s = shown[id]
    if s then
      -- The same one can come back with another size or scale.
      if not same(s.monitor, w.monitor) then
        s.monitor = w.monitor
        mark(s.gate)
        if s.open then mark(s.view) end
      end
    else
      s = { id = id, spec = w.spec, monitor = w.monitor, open = false }
      s.gate = new_owner(function()
        local v = s.spec.visible
        if type(v) == "function" then v = v(s.monitor) end
        return v == nil or (v and true or false)
      end)
      s.view = new_owner(function() return s.spec.view(s.monitor) end)
      -- Apart from the view: the compositor does it, and there is nothing to draw again.
      if type(s.spec.opacity) == "function" then
        s.fade = new_owner(function() return tonumber(s.spec.opacity(s.monitor)) or 1 end)
        s.fade.window = s
      end
      s.gate.window, s.view.window = s, s
      shown[id] = s
      mark(s.gate)
    end
  end
end

function __monitors(list)
  screens, plugged.list = list, list
  sync_windows()
end

local function open_spec(s)
  local e = { op = "show", window = s.id, monitor = s.monitor.name }
  for k, v in pairs(s.spec) do
    if PLAIN[type(v)] then e[k] = v
    elseif (k == "width" or k == "height" or k == "anchor_to" or k == "keyboard" or k == "title") and type(v) == "function" then e[k] = v(s.monitor)
    elseif k == "anchor" or k == "margin" then e[k] = v
    elseif (k == "on_close" or k == "on_key") and v then
      s[k] = s[k] or handler(v)
      e[k] = s[k]
    end
  end
  return e
end

---------------------------------------------------------------- turns

local running = {}
-- Starts and stops the services written in Lua. Says whether there was any.
local function settle()
  local due
  for name in pairs(moved) do
    if own[name] then
      due = due or {}
      due[#due + 1] = name
    end
  end
  for _, name in ipairs(due or {}) do
    moved[name] = nil
    local used = services_used[name] == "always" or (readers[name] or 0) > 0
    if used ~= (running[name] or false) then
      running[name] = used or nil
      own[name](used)
    end
  end
  return due ~= nil
end
-- Outside __flush, so that work done is not lost if a view gets stuck in an infinite loop.
local trees, pending = {}, {}

-- Runs what is dirty and hands Blood the new trees and the requests.
function __flush()
  -- A service tick or a pointer callback often leaves nothing for Blood.
  if dirty_count == 0 and #effects == 0 and #dead_parts == 0 and not base and not __theme
      and not next(moved) and not next(changed_parts) and not next(trees) then return end
  local rounds = 0
  -- Starting one of the services written in Lua can change what somebody reads.
  while dirty_count > 0 or settle() do
    rounds, round = rounds + 1, round + 1
    if rounds > 50 then error("the config keeps changing its own state without stopping while drawing", 0) end
    local batch = dirty
    dirty, dirty_count = {}, 0
    pending = batch
    for o in pairs(batch) do if o.watcher and not o.dead then attempt(o, "watch") end end
    -- First what is shown; then the views; last the components that no view touched.
    for o in pairs(batch) do
      if o.window and o.window.gate == o and not o.dead then
        local s = o.window
        local open = attempt(o, s.id)
        if open and not s.open then
          s.open = true
          local e = open_spec(s)
          if s.fade then
            s.opacity = attempt(s.fade, s.id) or 1
            e.opacity = s.opacity
          end
          effect(e)
          mark(s.view)
        elseif not open and s.open then
          s.open = false
          kill(s.view)
          s.view.dead = nil
          if s.fade then kill(s.fade); s.fade.dead = nil end
          s.view.ids = {}
          s.view.parts = {}
          effect { op = "hide", window = s.id }
        end
      elseif o.window and o.window.fade == o and not o.dead and o.window.open then
        local s = o.window
        local to = attempt(o, s.id)
        if to and to ~= s.opacity then
          s.opacity = to
          effect { op = "fade", window = s.id, to = to }
        end
      end
    end
    for o in pairs(batch) do
      if o.window and o.window.view == o and not o.dead and o.window.open then
        for p in pairs(batch) do if p.up then mark(p) end end
        local s = o.window
        local tree, ok = attempt(o, s.id)
        if ok then trees[s.id] = { t = "stack", tree } end
      end
    end
    for o in pairs(batch) do
      if o.up and not o.dead and o.round ~= round then
        if dirty[o] then dirty[o] = nil; dirty_count = dirty_count - 1 end
        local tree, ok = attempt(o, "component", o.props)
        if ok then
          o.tree = tree or {}
          changed_parts[o.id] = o
        end
      end
    end
  end

  -- `touched` are the windows that have to be built again.
  pending = {}
  local out = { trees = trees, parts = {}, touched = {}, dead = dead_parts, theme = __theme, base = base, effects = effects }
  for id, p in pairs(changed_parts) do
    if not p.dead then
      out.parts[id] = p.tree
      local root = p
      while root.up do root = root.up end
      if root.window then out.touched[root.window.id] = true end
    end
  end
  dead_parts, trees, base, __theme = {}, {}, nil, nil
  changed_parts = {}
  effects = {}

  -- A service lives while someone reads it.
  local last = moved
  moved = {}
  for name in pairs(last) do
    local used = services_used[name] == "always" or (readers[name] or 0) > 0
    if used ~= (running[name] or false) then
      running[name] = used or nil
      out.effects[#out.effects + 1] = { op = "service", name = name, on = used }
    end
  end
  return out
end

-- Reached here when Blood cut a turn short. `stuck` is the view that did not finish.
function __recover(message)
  owner = nil
  local left = pending
  if not stuck then error(message, 0) end
  for o in pairs(left) do if not o.done and o ~= stuck then mark(o) end end
  effect { op = "error", message = message, window = stuck.window and stuck.window.id }
  stuck = nil
  return __flush()
end

function __dispatch(id, ...)
  local f = handlers[id]
  if f then f(...) end
end

function __event(name, event, ...)
  local s = services[name]
  local listeners = s and s.events[event]
  if listeners then for _, f in ipairs(listeners) do f(...) end end
end

function __set_service(name, values)
  local s = services[name]
  for k, v in pairs(s and values or {}) do
    if v == false and s.optional == k then v = nil end
    s.set(k, v)
  end
end

-- The `fake` of `bloodshell shot`. `system` and others are made of parts, and any of them can have the field.
function __fake(name, values)
  for each in pairs(services) do
    if each == name or each:sub(1, #name + 1) == name .. "." then __set_service(each, values) end
  end
end

-- For `bloodshell check`: what each window was given, and what was read from a service that does not have it.
function __review()
  local specs, lost = {}, {}
  for i, spec in ipairs(declared) do
    local names = {}
    for k in pairs(spec) do names[#names + 1] = k end
    specs[i] = { name = spec.name, kind = spec.kind, names = names, anchor = spec.anchor, layer = spec.layer }
  end
  for name, s in pairs(services) do
    for k in pairs(s.cells) do
      if s.values[k] == nil and s.optional ~= k and not s.loose then
        local all = {}
        for other in pairs(s.values) do all[#all + 1] = other end
        for other in pairs(methods_of[name] or {}) do all[#all + 1] = other end
        lost[#lost + 1] = { service = name, field = k, all = all }
      end
    end
  end
  return { specs = specs, lost = lost }
end

-- How many times each window and component ran, for `bloodshell stats`.
function __runs()
  local out = {}
  local function count(o)
    local n, k = 0, 0
    for _, group in pairs(o.parts) do
      for _, p in pairs(group) do
        local a, b = count(p)
        n, k = n + p.runs + a, k + 1 + b
        o.ms, p.ms = (o.ms or 0) + (p.ms or 0), 0
      end
    end
    return n, k
  end
  for id, s in pairs(shown) do
    local n, k = count(s.view)
    out[id] = { view = s.view.runs, components = n, count = k, open = s.open, ms = s.view.ms or 0 }
  end
  return out
end

---------------------------------------------------------------- base

local modules, loading = {}, {}
__modules = modules
function require(name)
  local m = modules[name]
  if not m then error("could not find the module '" .. tostring(name) .. "' in the config folder", 2) end
  if m.done then return m.value end
  if loading[name] then error("the modules '" .. name .. "' require each other", 2) end
  loading[name] = true
  local v = m.run()
  loading[name] = nil
  m.done, m.value = true, v == nil and true or v
  return m.value
end

-- timer(ms, f) runs once; timer { every = ms, run = f } repeats. Returns something with :stop().
local Timer = {}
Timer.__index = Timer
function Timer:stop()
  if self.id then
    effect { op = "timer_stop", id = self.id }
    handlers[self.id] = nil
    self.id = nil
  end
end
function timer(a, f)
  local spec = type(a) == "table" and a or { after = a, run = f }
  local t = setmetatable({}, Timer)
  local again = spec.every ~= nil
  t.id = outside(function()
    if not again then handlers[t.id] = nil; t.id = nil end
    spec.run()
  end)
  effect { op = "timer", id = t.id, ms = span(spec.every or spec.after), again = again }
  return t
end

-- animate { from = 0, to = 1, ms = 200, ease = "out"|"in"|"linear", step = f(value), done = f }
-- Calls `step` once per frame. To move or fade a node, its `animate` property is enough,
-- which does not go through Lua.
local Tween = {}
Tween.__index = Tween
function Tween:stop()
  if self.id then
    effect { op = "animate_stop", id = self.id }
    handlers[self.id] = nil
    self.id = nil
  end
end
function animate(spec)
  local from, to = spec.from or 0, spec.to or 1
  local t = setmetatable({}, Tween)
  t.id = outside(function(k, over)
    if over then handlers[t.id] = nil; t.id = nil end
    spec.step(from + (to - from) * k)
    if over and spec.done then spec.done() end
  end)
  effect { op = "animate", id = t.id, ms = spec.ms or 200, ease = spec.ease }
  return t
end

env = setmetatable({}, { __index = function(_, k) return __env[k] end })
__env = {}
-- Where things go. The last three are created with the first file written there.
local function under(var, default) return function() return (env[var] or (env.HOME or "") .. default) .. "/bloodshell" end end
local places = {
  config = function() return __config end, runtime = function() return env.XDG_RUNTIME_DIR end,
  state = under("XDG_STATE_HOME", "/.local/state"), cache = under("XDG_CACHE_HOME", "/.cache"), data = under("XDG_DATA_HOME", "/.local/share"),
}
paths = setmetatable({}, { __index = function(_, k) return places[k] and places[k]() end })

function reload() effect { op = "reload" } end
function quit() effect { op = "quit" } end

-- For the pieces that go apart, in extras.lua.
__inner = { effect = effect, outside = outside, release = release, same = same, own = own_service, span = span, dress = dress, tone = tone }

local ipc_groups = {}
ipc = {}
function ipc.on(group, name, f)
  ipc_groups[group] = ipc_groups[group] or {}
  ipc_groups[group][name] = f
end
-- For whoever is waiting with `bloodshell ipc wait` or `listen`.
function ipc.emit(group, event, ...)
  local words = {}
  for i = 1, select("#", ...) do words[i] = tostring((select(i, ...))) end
  effect { op = "emit", topic = group .. " " .. event, text = table.concat(words, "\t") }
end
function __ipc_list()
  local out = {}
  for group, all in pairs(ipc_groups) do for name in pairs(all) do out[#out + 1] = group .. " " .. name end end
  table.sort(out)
  return table.concat(out, "\n")
end
function __ipc(group, name, ...)
  local g = ipc_groups[group]
  if not g then return { false, "there is no group '" .. tostring(group) .. "'" } end
  if not g[name] then return { false, "the group '" .. group .. "' has no '" .. tostring(name) .. "'" } end
  local v = g[name](...)
  return { true, v == nil and "" or tostring(v) }
end

---------------------------------------------------------------- processes and files

local next_job = 1
function __once(f)
  local id
  id = outside(function(...) release(id); f(...) end)
  return id
end

local Job = {}
Job.__index = Job
function Job:write(bytes) if self.running then effect { op = "job_write", id = self.id, bytes = bytes } end end
function Job:close() if self.running then effect { op = "job_write", id = self.id, bytes = "", done = true } end end
function Job:signal(n) if self.running then effect { op = "job_signal", id = self.id, signal = n or 15 } end end

-- spawn { cmd = { ... } or "shell line", on_line = f(line), on_exit = f(output, code, errors),
--         input = "text", stdin = true, dir = "/folder", env = { NAME = "value" }, clear_env = true }
local function command(spec)
  if not (spec.dir or spec.env or spec.clear_env) then return spec.cmd end
  local out = { "env" }
  if spec.clear_env then out[2] = "-i" end
  if spec.dir then out[#out + 1] = "--chdir=" .. spec.dir end
  for k, v in pairs(spec.env or {}) do out[#out + 1] = k .. "=" .. tostring(v) end
  for _, a in ipairs(type(spec.cmd) == "table" and spec.cmd or { "sh", "-c", spec.cmd }) do out[#out + 1] = a end
  return out
end
function spawn(spec)
  local job = setmetatable({ id = next_job, running = true }, Job)
  next_job = next_job + 1
  local line, exit = outside(spec.on_line), nil
  if spec.on_exit or spec.on_line then
    exit = outside(function(out, code, err)
      job.running = false
      release(line, exit)
      if spec.on_exit then spec.on_exit(out, code, err) end
    end)
  end
  effect { op = "spawn", id = job.id, cmd = command(spec), input = spec.input, stdin = spec.stdin, on_line = line, on_exit = exit or 0 }
  return job
end

-- exec(cmd) starts it and forgets it; exec(cmd, f(output, code, errors)) waits for the result.
function exec(cmd, f)
  if f then return spawn { cmd = cmd, on_exit = f } end
  effect { op = "spawn", id = next_job, cmd = cmd }
  next_job = next_job + 1
end

-- image_colors("/path.png", 5, f({ "#aabbcc", ... })): the colors that stand out, the most common first.
function image_colors(path, n, f)
  spawn { cmd = { "/proc/self/exe", "image-colors", tostring(n), path }, on_exit = function(out)
    local list = {}
    for c in out:gmatch("#%x+") do list[#list + 1] = c end
    f(list)
  end }
end

-- socket { path, on_open = f(self), on_line = f(line, self), on_close = f(self) }
local Socket, next_socket, sockets = {}, 1, {}
function Socket:write(bytes) effect { op = "socket_write", id = sockets[self].id, bytes = bytes } end
function Socket:close()
  local me = sockets[self]
  if not me.handler then return end
  effect { op = "socket_close", id = me.id }
  release(me.handler)
  me.handler, me.now.connected = nil, false
end
local function connection(id, spec)
  local me = { id = id, now = state { connected = false } }
  local self = setmetatable({}, { __index = function(_, k) return Socket[k] or me.now[k] end })
  sockets[self] = me
  me.handler = outside(function(what, line)
    if what == "line" then
      if spec.on_line then spec.on_line(line, self) end
    elseif what == "open" then
      me.now.connected = true
      if spec.on_open then spec.on_open(self) end
    else
      me.now.connected = false
      release(me.handler)
      if spec.on_close then spec.on_close(self) end
      effect { op = "socket_close", id = id }
      me.id, me.handler = 0, nil
    end
  end)
  return self, me
end
function socket(spec)
  local self, me = connection(next_socket, spec)
  next_socket = next_socket + 1
  effect { op = "socket", id = me.id, path = spec.path, handler = me.handler, framed = spec.framed }
  return self
end

-- socket_server { path, on_open, on_line, on_close }: the same functions, for each one that connects.
function socket_server(spec)
  local id = next_socket
  next_socket = id + 1
  local handler = outside(function(who)
    local self, me = connection(who, spec)
    effect { op = "socket_adopt", id = who, handler = me.handler }
    me.now.connected = true
    if spec.on_open then spec.on_open(self) end
  end)
  effect { op = "socket_server", id = id, path = spec.path, handler = handler }
  return { stop = function() release(handler); effect { op = "socket_close", id = id } end }
end

-- greetd: the login screen. It answers in order, so `asked` has what each answer that is missing is about.
do
  local link, asked = nil, {}
  local now = state { stage = "idle", user = "", prompt = "", secret = false, busy = false, info = "", error = "" }
  local function set(values) for k, v in pairs(values) do now[k] = v end end
  local function ask(kind, text)
    asked[#asked + 1] = kind
    now.busy = true
    link:write(text)
  end
  local function drop()
    ask("cancel_session", '{"type":"cancel_session"}')
    set { stage = "idle", prompt = "", secret = false }
  end
  -- `stale`: it was about a login that was already canceled.
  local function heard(text)
    local m, kind, stale = json.decode(text) or {}, table.remove(asked, 1), false
    if kind == "cancel_session" then
      now.busy = #asked > 0
      return
    end
    for _, k in ipairs(asked) do stale = stale or k == "cancel_session" end
    if stale or not kind then return end
    now.busy = #asked > 0
    if m.type == "auth_message" then
      local type, text = m.auth_message_type, m.auth_message or ""
      if type == "info" or type == "error" then
        now[type] = text
        return ask("answer", '{"type":"post_auth_message_response"}')
      end
      set { stage = "asking", prompt = text, secret = type == "secret" }
    elseif m.type == "success" then
      if kind == "start_session" then
        set { stage = "started" }
        return quit()
      end
      set { stage = "ready", prompt = "", secret = false }
    else
      drop()
      now.error = m.error_type == "auth_error" and "Wrong user or password" or m.description or "greetd did not answer"
    end
  end
  local function connect()
    if link then return true end
    if not greetd.available then
      now.error = "greetd is not running this"
      return false
    end
    link = socket { path = env.GREETD_SOCK, framed = true, on_line = heard, on_close = function()
      link, asked = nil, {}
      set { stage = "idle", prompt = "", secret = false, busy = false, error = "greetd closed the connection" }
    end }
    return true
  end
  greetd = setmetatable({}, { __index = function(_, k)
    if k == "available" then return env.GREETD_SOCK ~= nil end
    return now[k]
  end })
  function greetd.login(user)
    if not connect() then return end
    if now.stage ~= "idle" or #asked > 0 then drop() end
    set { user = user, info = "", error = "" }
    ask("create_session", json.encode { type = "create_session", username = user })
  end
  function greetd.respond(text)
    if now.stage ~= "asking" or now.busy then return end
    set { info = "", error = "" }
    ask("answer", json.encode { type = "post_auth_message_response", response = text })
  end
  function greetd.cancel() if link and (now.stage ~= "idle" or now.busy) then drop() end end
  function greetd.launch(cmd, vars)
    if now.stage ~= "ready" or now.busy then return end
    local list = {}
    for k, v in pairs(vars or {}) do list[#list + 1] = k .. "=" .. v end
    if type(cmd) == "string" then cmd = { "/bin/sh", "-c", cmd } end
    ask("start_session", ('{"type":"start_session","cmd":%s,"env":%s}'):format(json.encode(cmd), #list > 0 and json.encode(list) or "[]"))
  end
end

-- idle { after = 300, run = f(idle) }: `run` hears when nobody has touched anything for that many seconds, and
-- when somebody comes back. It returns `self.idle`, which a view can read, and `self:stop()`.
function idle(spec)
  local now = state { idle = false }
  local id = outside(function(on)
    now.idle = on
    if spec.run then spec.run(on) end
  end)
  effect { op = "idle", id = id, after = spec.after, own = spec.ignore_inhibitors and true or false }
  local function stop()
    if not id then return end
    effect { op = "idle_stop", id = id }
    release(id)
    id, now.idle = nil, false
  end
  return setmetatable({}, { __index = function(_, k) if k == "idle" then return now.idle elseif k == "stop" then return stop end end })
end

-- shortcut { name, key = "Super+space", description, on_press, on_release }: a key that works from anywhere. Hyprland
-- says which one, with the `global` dispatcher and "bloodshell:name"; in the others the key runs
-- `bloodshell ipc call shortcut NAME`. `bloodshell binds` writes both, with `key`.
local MODS = { super = true, ctrl = true, alt = true, shift = true }
function shortcut(spec)
  for m in (spec.key or ""):gmatch("([^+]*)%+") do
    if not MODS[m:lower()] then error("the key '" .. spec.key .. "' has '" .. m .. "', which is not Super, Ctrl, Alt or Shift", 2) end
  end
  local function heard(down)
    local f = down and spec.on_press or not down and spec.on_release
    if f then f() end
  end
  ipc.on("shortcut", spec.name, function(how)
    if how ~= "up" then heard(true) end
    -- Without another call when it is let go, it was a tap.
    if how == "up" or how == "tap" then heard(false) end
  end)
  effect { op = "shortcut", name = spec.name, key = spec.key, both = spec.on_release and true or false, description = spec.description or spec.name, id = outside(heard) }
end

-- capture("eDP-1", "/path.ppm", f(ok)): saves what is shown on that monitor.
function capture(monitor, path, f) effect { op = "capture", monitor = monitor, path = path, id = __once(f) } end

-- While it is true, the screen does not turn off or lock by itself.
function idle_inhibit(on) effect { op = "idle_inhibit", on = on and true or false } end

file = {}
-- The text of the file, or nil if it cannot be read.
function file.read(path, f)
  local id
  id = outside(function(text) release(id); f(text) end)
  effect { op = "file_read", path = path, handler = id }
end

function file.write(path, text) effect { op = "file_write", path = path, text = text } end
-- Calls f(text) now and each time it changes. Returns something with :stop().
function file.watch(path, f)
  local id = outside(f)
  effect { op = "file_watch", path = path, handler = id }
  return { stop = function() release(id); effect { op = "file_unwatch", handler = id } end }
end

---------------------------------------------------------------- time and data

local minute, second = native("minute", nil, { at = __time() - __time() % 60 }), native("second", nil, { at = __time() })
-- How dates are written: `days` from Monday, and `sunday` if weeks start on it.
time = { names = {
  days = { "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday" }, days_short = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" },
  months = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" },
  months_short = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" },
  am = "AM", pm = "PM", date = "%Y-%m-%d", time = "%H:%M:%S", sunday = false } }
-- The ones of the user, if it is not English.
function __dates(text)
  local l, n = {}, time.names
  for line in text:gmatch("([^\n]*)\n?") do l[#l + 1] = line end
  for i = 1, 7 do n.days_short[i], n.days[i] = l[i % 7 + 1], l[i % 7 + 8] end
  for i = 1, 12 do n.months_short[i], n.months[i] = l[i + 14], l[i + 26] end
  n.am, n.pm, n.date, n.time, n.sunday = l[39], l[40], l[41], l[42], l[43] == "1"
end
local NAMED = {
  a = function(d, n) return n.days_short[d.weekday] end, A = function(d, n) return n.days[d.weekday] end,
  b = function(d, n) return n.months_short[d.month] end, B = function(d, n) return n.months[d.month] end,
  p = function(d, n) return d.hour < 12 and n.am or n.pm end,
}
NAMED.h = NAMED.b
local function named_date(at, format)
  -- `%x` and `%X` are the date and the time as they are written there. Some languages mark theirs with E and O.
  format = format:gsub("%%([%%xX])", function(k) return k == "x" and time.names.date or k == "X" and time.names.time end)
    :gsub("%%[EO](%a)", "%%%1"):gsub("%%([%%r])", function(k) return k == "r" and "%I:%M:%S %p" end)
  local d
  return __date(at, (format:gsub("%%(.)", function(k)
    if not NAMED[k] then return end
    d = d or __date(at)
    return (NAMED[k](d, time.names):gsub("%%", "%%%%"))
  end)))
end
-- Local time with the strftime marks. Inside a view it updates by itself: every second if the
-- format shows them, otherwise every minute. With `at` (seconds since 1970) it is a fixed date.
function time.format(format, at)
  if not at then
    local tick = (format:find("%%[STXr]") and second or minute).at
    at = owner and tick or __time()
  end
  return format:find("%%[aAbBhprxXEO]") and named_date(at, format) or __date(at, format)
end
-- Table with year, month, day, hour, min, sec, weekday (1 is Monday) and yday.
function time.date(at)
  if not at then
    local tick = minute.at
    at = owner and tick or __time()
  end
  return __date(at)
end
function time.now() return __time() end
function time.epoch(year, month, day, hour, min) return __epoch(year, month, day or 1, hour or 0, min or 0) end

-- What Hyprland, Sway, niri and the ones with ext-workspace-v1 have in common.
wm = native("wm", { "focus_workspace", "command" }, { kind = "", workspaces = {}, monitors = {}, window = { title = "", app = "" } })

json = { decode = function(text) return __json(text) end, encode = function(value) return __json_text(value) end }

-- Several services under one name: each field starts only the part that measures it.
-- `parts` says which fields each one has, with its initial value; Blood knows it as "name.part".
-- The methods and the `defaults` fields belong to the main service, "name".
local function group(name, parts, methods, defaults)
  local main, where = native(name, methods, defaults), {}
  for part, fields in pairs(parts) do
    local s = native(name .. "." .. part, nil, fields)
    for k in pairs(fields) do where[k] = s end
  end
  local out = {}
  -- keep("cpu") keeps that part on even if nobody reads it; keep() alone keeps the main service.
  function out.keep(part) if part then always(name .. "." .. part) else main.keep() end end
  return setmetatable(out, {
    __index = function(_, k) return (where[k] or main)[k] end,
    __newindex = function(_, k) error(name .. "." .. tostring(k) .. " is read-only", 2) end,
  })
end

-- All the windows are a separate part: Hyprland is asked for them only if someone reads them.
hypr = group("hypr", { windows = { windows = {} } }, { "dispatch", "query" },
  { available = false, lua = false, monitors = {}, workspaces = {}, window = {}, urgent = {}, focused_monitor = "", active_workspace = 0 })

-- Sway only. Its events come as Sway sends them, and it is asked only for the ones somebody listens to.
sway = group("sway", { mode = { mode = "default" } }, { "command", "query" }, { available = false })
do
  local on = methods_of.sway.on
  methods_of.sway.on = function(event, f)
    if event ~= "error" then effect { op = "call", service = "sway", method = "listen", args = { event } } end
    return on(event, f)
  end
end

system = group("system", {
  cpu = { cpu = 0, cores = {}, cpu_history = {} },
  load = { load = { 0, 0, 0 } },
  memory = { memory = { used = 0, total = 0, ratio = 0, swap_used = 0, swap_total = 0 } },
  uptime = { uptime = 0 },
  kernel = { kernel = "" },
  sensors = { sensors = {} },
  thermal = { temperatures = {}, fans = {} },
  disk = { disk = { used = 0, total = 0, free = 0 } },
  disks = { disks = {} },
  locks = { caps_lock = false, num_lock = false },
  processes = { processes = {} },
}, { "top_memory" })

-- What its driver does not say is nil.
gpu = native("gpu", nil, { available = false, vendor = "", driver = "", asleep = false, list = {} })

brightness = group("brightness", { list = { list = {} } }, { "set" }, { available = false, percent = 0, error = "" })

session = native("session", { "lock", "suspend", "hibernate", "hybrid_sleep", "suspend_then_hibernate", "power_off", "reboot", "logout" },
  { available = false, id = "", kind = "", active = false, locked = false, idle = false, can = {} })
do
  local known = methods_of.session
  local on, last = known.on, 0
  local function ask(method, ...) effect { op = "call", service = "session", method = method, args = { ... } } end
  -- Whoever wants to do something before the machine sleeps has to be waited for.
  function known.on(event, f)
    if event == "sleep" then ask("guard") end
    return on(event, f)
  end
  -- inhibit("sleep:idle", "Copying files"): it does not happen until stop() is called.
  function known.inhibit(what, why)
    last = last + 1
    local id = last
    ask("inhibit", id, what, why or "")
    return { stop = function() ask("release", id) end }
  end
end

audio = native("audio", { "set_volume", "set_muted", "set_mic_volume", "set_mic_muted", "set_node_volume", "set_node_muted", "set_default", "set_channels" },
  { available = false, volume = 0, muted = false, mic_volume = 0, mic_muted = false, nodes = {}, error = "" })
-- listen(id, f({ left, right })): how loud it sounds, about 30 times per second, until it is stopped.
function methods_of.audio.listen(id, f)
  methods_of.audio.keep()
  local handler
  handler = outside(function(peaks) if not peaks then release(handler); handler = nil end; f(peaks) end)
  effect { op = "call", service = "audio", method = "listen", args = { id, handler } }
  return { stop = function()
    if not handler then return end
    effect { op = "call", service = "audio", method = "deafen", args = { handler } }
    release(handler)
    handler = nil
  end }
end

do
  local service = native("apps", { "launch" }, { list = {} })
  local values = services.apps.values
  local folders, icons, count, index, seen = nil, {}, 0, {}, nil
  local extra = {}
  apps = setmetatable({}, {
    __index = function(_, k) return extra[k] or service[k] end,
    __newindex = function(_, k) error("apps." .. tostring(k) .. " is read-only", 2) end,
  })

  -- If a program is installed or removed, what was known about icons and names is no longer valid.
  local function fresh()
    if values.list ~= seen then folders, icons, count, index, seen = nil, {}, 0, {}, values.list end
  end
  -- The icon path, or nil. With a full path it returns the same path, if it exists.
  function extra.icon(name)
    if not name or name == "" then return end
    fresh()
    local path = icons[name]
    if path == nil then
      local home = env.HOME or ""
      folders = folders or __icon_folders(home, env.XDG_CONFIG_HOME or home .. "/.config",
        (env.XDG_DATA_HOME or home .. "/.local/share") .. ":" .. (env.XDG_DATA_DIRS or "/usr/local/share:/usr/share"))
      path = __icon(folders, (name:gsub("^file://", "")))
      if count == 512 then icons, count = {}, 0 end
      icons[name], count = path, count + 1
    end
    return path ~= "" and path or nil
  end
  -- The program of a window or a notification: by id, class, name or order, ignoring case
  -- (except for accented letters).
  function extra.find(name)
    if not name or name == "" then return end
    local list = service.list
    fresh()
    if not next(index) then
      local function put(k, app) k = k:lower(); if k ~= "" and not index[k] then index[k] = app end end
      for _, app in ipairs(list) do put(app.id, app) end
      for _, app in ipairs(list) do put(app.class, app) end
      for _, app in ipairs(list) do put(app.name, app) end
      -- org.gnome.Nautilus is also "nautilus".
      for _, app in ipairs(list) do put(app.id:match("([^.]*)$"), app) end
      for _, app in ipairs(list) do put(app.exec:match("^\"?([^%s\"]*)"):match("([^/]*)$"), app) end
    end
    return index[name:lower()] or index[name:lower():gsub("%.desktop$", "")]
  end
end

---------------------------------------------------------------- D-Bus services

battery = native("battery", nil, { available = false, percent = 0, state = "unknown", charging = false, plugged = false, full = false,
  to_full = 0, to_empty = 0, health = -1, rate = 0, energy = 0, capacity = 0, on_battery = false, devices = {}, batteries = {} })
power = native("power", { "set_profile" }, { available = false, profile = "", profiles = {}, degraded = "", holds = {} })

media = native("media", { "play_pause", "next", "previous", "stop", "seek", "set_shuffle", "set_loop", "set_volume", "set_rate",
  "set_fullscreen", "raise", "quit", "open", "metadata" }, { players = {} })
-- Where a player is, in seconds. In a view it advances by itself while playing.
function methods_of.media.position(p)
  local at = p.position
  if p.status == "Playing" then
    local tick = owner and second.at
    at = at + ((tick and math.max(tick, p.position_at) or __time()) - p.position_at) * p.rate
  end
  return p.length > 0 and math.min(at, p.length) or at
end

notifications = native("notifications", { "dismiss", "expire", "invoke", "reply", "support" }, { available = false, list = {} })
bluetooth = native("bluetooth", { "set_enabled", "scan", "connect", "disconnect", "pair", "forget", "cancel_pair",
  "set_trusted", "set_blocked", "rename", "set_discoverable", "set_pairable", "use" },
  { adapters = {}, available = false, enabled = false, discovering = false, discoverable = false, pairable = false, name = "", devices = {} })
tray = native("tray", { "activate", "secondary", "context_menu", "scroll", "open_menu", "open_submenu", "menu_click", "close_menu" },
  { items = {}, menus = {} })

polkit = native("polkit", { "respond", "cancel" }, { available = false })
-- Before any request, `polkit.request` is nil. Blood sends `false`: a nil does not travel in a table.
services.polkit.optional = "request"

-- Traffic is measured every 2 seconds: it is a separate part so it only runs if someone shows it.
network = group("network", { traffic = { down = 0, up = 0, down_history = {}, up_history = {}, gateway = "" } },
  { "set_enabled", "scan", "connect", "disconnect", "forget" },
  { available = false, enabled = false, wifi_connected = false, wired_connected = false, ssid = "", strength = 0, interface = "",
    address = "", speed = 0, networks = {}, busy = false, scanning = false, state = "", connectivity = "unknown" })
clipboard = native("clipboard", { "copy", "read" }, { text = "" })
-- What text fields use.
function __paste() clipboard.read(function(text) if text ~= "" then effect { op = "insert", text = text } end end) end
function __copy(text) clipboard.copy(text) end

windows = native("windows", { "focus", "close", "set_maximized", "set_minimized", "set_fullscreen" }, { available = false, list = {} })

---------------------------------------------------------------- screen lock

lock = native("lock", nil, { active = false, locked = false, checking = false, prompt = "", error = "", info = "" })
do
  local lock, ready = lock, false
  -- lock_screen { experimental = true, pam_dir = "...", pam_service = "login", view = f(monitor) }: what is shown while the session is locked.
  -- Opening, closing and unlocking belong to Blood: there is nothing to do it with here.
  function lock_screen(spec)
    if spec.experimental ~= true then error("lock_screen is experimental: to use it, set experimental = true", 2) end
    if type(spec.view) ~= "function" then error("lock_screen is missing view", 2) end
    if ready then error("there is already a lock_screen", 2) end
    local pam_service, pam_dir = spec.pam_service, spec.pam_dir
    if pam_service == nil then pam_service = "login" end
    if pam_dir == nil then pam_dir = "" end
    if type(pam_service) ~= "string" then error("lock_screen pam_service must be a string", 2) end
    if type(pam_dir) ~= "string" then error("lock_screen pam_dir must be a string", 2) end
    if pam_service == "" then error("lock_screen pam_service must not be empty", 2) end
    if #pam_service > 255 or pam_service == "." or pam_service == ".." or pam_service:find("[^A-Za-z0-9_.%-]") then
      error("lock_screen pam_service must be at most 255 letters, digits, '.', '_' or '-'", 2)
    end
    if pam_dir:find("\0", 1, true) then error("lock_screen pam_dir must not contain a NUL byte", 2) end
    ready = true
    effect { op = "lock_config", service = pam_service, dir = pam_dir }
    declare("lock", { each = "monitor", view = spec.view, visible = function() return lock.active end })
  end
  function session_lock()
    if not ready then error("session_lock needs a lock_screen", 2) end
    effect { op = "lock" }
  end
end
