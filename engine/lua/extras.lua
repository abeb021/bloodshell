-- What is not loaded unless the config names it: each piece goes apart, and one that uses none does not pay for
-- them. The names are found by tools/embed.py.

---------------------------------------------------------------- colors

local named, all_named = state {}

-- Red, green, blue and opacity, from 0 to 255, of a color written in any of the ways a node accepts.
local function parts_of(c, depth)
  -- Worked out from the others, each time.
  if type(c) == "function" then c = c() end
  local name, part = tostring(c):match("^(.-)/([%d.]+)$")
  name = name or tostring(c)
  local r, g, b, a
  local hex = name:match("^#(%x+)$")
  if hex and #hex == 3 then
    r, g, b, a = tonumber(hex:sub(1, 1), 16) * 17, tonumber(hex:sub(2, 2), 16) * 17, tonumber(hex:sub(3, 3), 16) * 17, 255
  elseif hex and (#hex == 6 or #hex == 8) then
    r, g, b = tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
    a = #hex == 8 and tonumber(hex:sub(7, 8), 16) or 255
  elseif name == "transparent" then
    r, g, b, a = 0, 0, 0, 0
  elseif named[name] and (depth or 0) < 20 then
    r, g, b, a = parts_of(named[name], (depth or 0) + 1)
  else
    error("there is no color '" .. name .. "' in the theme", 0)
  end
  return r, g, b, part and a * tonumber(part) / 100 or a
end
local function join(r, g, b, a)
  local out = string.format("#%02x%02x%02x", math.floor(r + 0.5), math.floor(g + 0.5), math.floor(b + 0.5))
  return a >= 254.5 and out or out .. string.format("%02x", math.floor(a + 0.5))
end

-- theme { bg = "#1e1e2e", accent = "#89b4fa", hot = "accent" }: colors with a name, for any property. Called again,
-- it changes the ones it brings, and the windows are painted again without running their views. A number is a measure:
-- `gap = 8` for `gap = "gap"`.
function theme(t)
  if t then
    for k, v in pairs(t) do named[k] = v end
    -- All of them: one may be the name of another that has just changed.
    __theme = {}
    for k, v in pairs(all_named) do __theme[k] = type(v) == "number" and v or join(parts_of(v)) end
  end
  return named
end
function mix(a, b, k)
  local r, g, bl, al = parts_of(a)
  local r2, g2, b2, a2 = parts_of(b)
  k = k or 0.5
  return join(r + (r2 - r) * k, g + (g2 - g) * k, bl + (b2 - bl) * k, al + (a2 - al) * k)
end
function lighten(c, k) return mix(c, "#ffffff", k or 0.1) end
function darken(c, k) return mix(c, "#000000", k or 0.1) end
__inner.parts_of, __inner.join, __inner.names = parts_of, join, all_named

---------------------------------------------------------------- widgets

local function pick(n, k, default)
  local v = n[k]
  n[k] = nil
  if v == nil then return default end
  return v
end
local function unit(v) return v ~= v and 0 or v < 0 and 0 or v > 1 and 1 or v end
local tone = __inner.tone

-- ring { value = 0..1, size, thick, color, track, from, to, round }: progress around a circle, with its content in
-- the middle. `from` and `to` are turns from the top: from -0.35 to 0.35 it is a gauge.
function ring(n)
  local value, size, thick = unit(pick(n, "value", 0)), pick(n, "size", 32), pick(n, "thick", 4)
  local color, track = pick(n, "color", tone("accent", "#ffffff")), pick(n, "track", tone("ink/13", "#ffffff22"))
  local from, to, round = pick(n, "from", 0), pick(n, "to", 1), pick(n, "round")
  local mid, radius, stop = size / 2, (size - thick) / 2, from + (to - from) * value
  local draw = {}
  local function stretch(a, b, c)
    draw[#draw + 1] = { "arc", mid, mid, radius, a, b, c, thick }
    if round and b - a < 1 then
      for _, at in ipairs { a, b } do
        local angle = at * 2 * math.pi
        draw[#draw + 1] = { "circle", mid + math.sin(angle) * radius, mid - math.cos(angle) * radius, thick / 2, c }
      end
    end
  end
  if track then stretch(from, to, track) end
  if value > 0 then stretch(from, stop, color) end
  n.w, n.h = size, size
  local inside = { align = "center", justify = "center", w_frac = 1, h_frac = 1 }
  for i = 1, #n do inside[i], n[i] = n[i], nil end
  n[1], n[2] = canvas { w = size, h = size, draw = draw }, #inside > 0 and row(inside) or nil
  return stack(n)
end

-- spinner { size, thick, color, time }: something is being waited for. The engine turns it: Lua does not run.
function spinner(n)
  local size, thick = pick(n, "size", 16), pick(n, "thick", 2)
  n.w, n.h = size, size
  n.draw = { { "arc", size / 2, size / 2, (size - thick) / 2, 0, 0.7, pick(n, "color", tone("accent", "#ffffff")), thick } }
  n.loop = { rotate = 360, time = pick(n, "time", 900), back = false }
  return canvas(n)
end

-- bars { values = { 0..1, ... }, w, h, gap, color, radius, align = "end" | "center" | "start" }
function bars(n)
  local values, gap, color = pick(n, "values", {}), pick(n, "gap", 2), pick(n, "color", tone("accent", "#ffffff"))
  local side, radius = pick(n, "align", "end"), pick(n, "radius", 1)
  n.w, n.h = n.w or #values * (3 + gap) - gap, n.h or 16
  local each, draw = (n.w - gap * (#values - 1)) / math.max(#values, 1), {}
  for i, v in ipairs(values) do
    local h = math.max(unit(v) * n.h, 1)
    local y = side == "center" and (n.h - h) / 2 or side == "start" and 0 or n.h - h
    draw[i] = { "rect", (i - 1) * (each + gap), y, each, h, color, radius }
  end
  n.draw = draw
  return canvas(n)
end

-- corner { at = "top_left", size, color }: what is missing for a bar and the edge of the screen to join in a curve.
local CORNERS = {
  top_left = "M 0 0 L 1 0 C .4477 0 0 .4477 0 1 Z", top_right = "M 1 0 L 1 1 C 1 .4477 .5523 0 0 0 Z",
  bottom_right = "M 1 1 L 0 1 C .5523 1 1 .5523 1 0 Z", bottom_left = "M 0 1 L 0 0 C 0 .5523 .4477 1 1 1 Z",
}
function corner(n)
  local at, size = pick(n, "at", "top_left"), pick(n, "size", 12)
  local path = CORNERS[at]
  if not path then error("`at` of a corner is top_left, top_right, bottom_right or bottom_left, not '" .. tostring(at) .. "'", 2) end
  n.w, n.h = size, size
  n.draw = { { "path", (path:gsub("[%d.]+", function(v) return string.format("%.4f", v * size) end)), pick(n, "color", "#000000") } }
  return canvas(n)
end

-- divider { vertical, thick, color }: a line between two things, across the parent.
function divider(n)
  local thick, vertical = pick(n, "thick", 1), pick(n, "vertical")
  n.bg, n.align_self = pick(n, "color", tone("line", "#ffffff22")), n.align_self or "stretch"
  if vertical then n.w = thick else n.h = thick end
  return row(n)
end

-- badge { "3", bg, color, size }: a number or a word in a pill. Without text there is nothing.
function badge(n)
  if type(n) ~= "table" then n = { n } end
  if n[1] == nil or n[1] == "" or n[1] == 0 then return nil end
  local size = pick(n, "size", 10)
  local high = math.ceil(size * 1.6)
  n[1] = text { n[1], size = size, weight = pick(n, "weight", 700), color = pick(n, "color", tone("on_danger", "#ffffff")) }
  n.bg, n.h, n.min_w, n.radius = n.bg or tone("danger", "#e64553"), n.h or high, n.min_w or high, n.radius or high / 2
  n.pad_x, n.justify = n.pad_x or math.ceil(size * 0.45), n.justify or "center"
  return row(n)
end

-- tabs { items = { "Day", "Week" }, selected = 1, on_select = f(i), w, h, bg, color, active_bg, active_color }
-- The mark of the chosen one slides from one to the other.
function tabs(n)
  local items, selected, choose = pick(n, "items", {}), pick(n, "selected", 1), pick(n, "on_select")
  local size, color, hot = pick(n, "size"), pick(n, "color"), pick(n, "active_color")
  local mark, ms = pick(n, "active_bg", tone("ink/13", "#ffffff22")), pick(n, "animate", 160)
  n.w, n.h, n.radius = n.w or #items * 80, n.h or 28, n.radius or 8
  local each, radius = (n.w - 4) / math.max(#items, 1), math.max(n.radius - 2, 0)
  local all = { w = n.w - 4, h = n.h - 4 }
  for i, item in ipairs(items) do
    all[i] = button { key = i, w = each, h = n.h - 4, radius = radius, on_click = choose and function() choose(i) end,
      type(item) == "table" and item or text { item, size = size, color = i == selected and hot or color, animate = ms } }
  end
  n.bg, n.pad = n.bg or tone("ink/7", "#ffffff11"), 2
  n[1], n[2] = row { w = each, h = n.h - 4, radius = radius, bg = mark, x = (selected - 1) * each, animate = ms }, row(all)
  return stack(n)
end

-- calendar { year, month, today = { year, month, day }, on_pick = f(day), cell, days, color, weak, active_bg, active_color }
-- One month, by weeks that start as they do in the language of the user; with `sunday`, on Sunday.
function calendar(n)
  local year, month, now = pick(n, "year"), pick(n, "month"), pick(n, "today", time.date())
  year, month = year or now.year, month or now.month
  local cell, choose, sunday = pick(n, "cell", 28), pick(n, "on_pick"), pick(n, "sunday", time.names.sunday)
  local color, weak, size = pick(n, "color"), pick(n, "weak", tone("muted", "#ffffff66")), pick(n, "size", 12)
  local mark, hot = pick(n, "active_bg", tone("accent", "#ffffff33")), pick(n, "active_color", tone("on_accent"))
  local names = pick(n, "days")
  if not names then
    names = {}
    -- Two letters, that can be more than two bytes.
    for i = 1, 7 do names[i] = time.names.days_short[sunday and (i + 5) % 7 + 1 or i]:match("^[%z\1-\127\194-\244][\128-\191]*[%z\1-\127\194-\244]?[\128-\191]*") end
  end
  -- At noon, so that a change of hour does not move the day.
  local first = time.date(time.epoch(year, month, 1, 12)).weekday
  local total = time.date(time.epoch(month == 12 and year + 1 or year, month == 12 and 1 or month + 1, 1, 12) - 86400).day
  n.cols, n.w = 7, n.w or cell * 7
  for i = 1, 7 do n[i] = row { w = cell, h = cell, justify = "center", text { names[i], size = size, color = weak } } end
  for _ = 1, sunday and first % 7 or first - 1 do n[#n + 1] = row { w = cell, h = cell } end
  for day = 1, total do
    local on = now.year == year and now.month == month and now.day == day
    n[#n + 1] = row { key = "day-" .. day, w = cell, h = cell, radius = cell / 2, justify = "center", bg = on and mark or nil,
      on_click = choose and function() choose(day) end, cursor = choose and "pointer" or nil,
      text { day, size = size, color = on and hot or color } }
  end
  return grid(n)
end

---------------------------------------------------------------- look

-- The names that everything ready-made uses: the pieces of the kit do not know the config they go in. A theme that gives only some of them gets the others worked out from those.
local parts_of, join = __inner.parts_of, __inner.join
local function light(c)
  local r, g, b = parts_of(c)
  local function line(v) v = v / 255; return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4 end
  return 0.2126 * line(r) + 0.7152 * line(g) + 0.0722 * line(b)
end
-- How much two colors can be told apart, from 1 to 21. A text needs 4.5.
function contrast(a, b)
  a, b = light(a), light(b)
  if a < b then a, b = b, a end
  return (a + 0.05) / (b + 0.05)
end
local function over(name) return function() return contrast(name, "#ffffff") > contrast(name, "#111111") and "#ffffff" or "#111111" end end
local function between(a, b, k) return function() return mix(a, b, k) end end
theme {
  bg = "#111318", surface = between("bg", "ink", 0.05), raised = between("surface", "ink", 0.08), ink = "#e2e2e9",
  muted = between("ink", "surface", 0.35), line = between("surface", "ink", 0.15),
  accent = "#adc6ff", on_accent = over("accent"), soft = between("surface", "accent", 0.25), on_soft = "ink",
  danger = "#ffb4ab", on_danger = over("danger"), warning = "#f0c062", success = "#8fd79b", shadow = "#00000066",
  radius_s = 6, radius = 12, radius_l = 20, gap_s = 4, gap = 8, gap_l = 16, size_s = 11, size = 13, size_l = 17,
}

---------------- a theme from one color

local function cbrt(v) return v < 0 and -((-v) ^ (1 / 3)) or v ^ (1 / 3) end
local function line(v) v = v / 255; return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4 end
local function curve(v) return (v <= 0.0031308 and v * 12.92 or 1.055 * v ^ (1 / 2.4) - 0.055) * 255 end
-- OKLCH: lightness, how vivid it is and its hue. Two colors with the same lightness look just as light.
local function lch(c)
  local r, g, b = parts_of(c)
  r, g, b = line(r), line(g), line(b)
  local l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
  local m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
  local s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
  local x = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
  local y = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
  return 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, math.sqrt(x * x + y * y), math.atan2(y, x)
end
local function rgb(L, C, h)
  local x, y = C * math.cos(h), C * math.sin(h)
  local l, m, s = L + 0.3963377774 * x + 0.2158037573 * y, L - 0.1055613458 * x - 0.0638541728 * y, L - 0.0894841775 * x - 1.2914855480 * y
  l, m, s = l * l * l, m * m * m, s * s * s
  return 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
end
-- The color of a hue with a tone from 0 to 100, which is the L* of CIE. With 50 between two tones, the contrast is
-- always more than 4.5: that is why the tones say what goes with what, and not the color.
local function tone(h, C, t)
  local want = t > 8 and ((t + 16) / 116) ^ 3 or t / 903.3
  if t <= 0 then return "#000000" elseif t >= 100 then return "#ffffff" end
  local low, high = 0, C
  local r, g, b
  -- As vivid as it can be at that lightness.
  for i = 1, 9 do
    local c, L = i == 1 and C or (low + high) / 2, cbrt(want)
    for _ = 1, 4 do
      r, g, b = rgb(L, c, h)
      L = L * cbrt(want / math.max(0.2126 * r + 0.7152 * g + 0.0722 * b, 1e-5))
    end
    r, g, b = rgb(L, c, h)
    if math.min(r, g, b) >= -0.0005 and math.max(r, g, b) <= 1.0005 then
      if i == 1 then break end
      low = c
    else high = c end
  end
  local function fit(v) return curve(v < 0 and 0 or v > 1 and 1 or v) end
  return join(fit(r), fit(g), fit(b), 255)
end

-- The names of Material: they are the ones that matugen's templates use.
local TONES = {
  -- name = { hue, tone in dark, tone in light }
  primary = { "p", 80, 40 }, on_primary = { "p", 20, 100 }, primary_container = { "p", 30, 90 }, on_primary_container = { "p", 90, 10 },
  secondary = { "s", 80, 40 }, on_secondary = { "s", 20, 100 }, secondary_container = { "s", 30, 90 }, on_secondary_container = { "s", 90, 10 },
  tertiary = { "t", 80, 40 }, on_tertiary = { "t", 20, 100 }, tertiary_container = { "t", 30, 90 }, on_tertiary_container = { "t", 90, 10 },
  error = { "e", 80, 40 }, on_error = { "e", 20, 100 }, error_container = { "e", 30, 90 }, on_error_container = { "e", 90, 10 },
  background = { "n", 6, 98 }, on_background = { "n", 90, 10 }, surface = { "n", 6, 98 }, on_surface = { "n", 90, 10 },
  surface_dim = { "n", 6, 87 }, surface_bright = { "n", 24, 98 }, surface_container_lowest = { "n", 4, 100 }, surface_container_low = { "n", 10, 96 },
  surface_container = { "n", 12, 94 }, surface_container_high = { "n", 17, 92 }, surface_container_highest = { "n", 22, 90 },
  surface_variant = { "v", 30, 90 }, on_surface_variant = { "v", 80, 30 }, outline = { "v", 60, 50 }, outline_variant = { "v", 30, 80 },
  inverse_surface = { "n", 90, 20 }, inverse_on_surface = { "n", 20, 95 }, inverse_primary = { "p", 40, 80 }, surface_tint = { "p", 80, 40 },
  shadow = { "n", 0, 0 }, scrim = { "n", 0, 0 }, warning = { "w", 82, 40 }, success = { "g", 80, 40 },
}
local MINE = {
  bg = "surface", surface = "surface_container", raised = "surface_container_highest", ink = "on_surface", muted = "on_surface_variant",
  line = "outline_variant", accent = "primary", on_accent = "on_primary", soft = "primary_container", on_soft = "on_primary_container",
  danger = "error", on_danger = "on_error", warning = "warning", success = "success",
}
local function roles(seed)
  local _, C, h = lch(seed)
  -- A gray gives grays.
  local vivid = C < 0.02 and C or math.min(math.max(C, 0.09), 0.19)
  local hues = {
    p = { h, vivid }, s = { h, vivid / 3 }, t = { h + math.pi / 3, vivid / 1.8 }, n = { h, math.min(vivid / 8, 0.012) }, v = { h, math.min(vivid / 5, 0.022) },
    e = { 0.45, 0.19 }, w = { 1.45, 0.13 }, g = { 2.6, 0.13 },
  }
  local dark, bright = { source_color = join(parts_of(seed)) }, { source_color = join(parts_of(seed)) }
  for name, t in pairs(TONES) do
    local hue = hues[t[1]]
    dark[name], bright[name] = tone(hue[1], hue[2], t[2]), tone(hue[1], hue[2], t[3])
  end
  return dark, bright
end
-- The most vivid of the ones that take up a good part of the image.
local function seed_of(list)
  local best, most = list[1], 0
  for i, c in ipairs(list) do
    local L, C = lch(c)
    local score = C * (1 - (i - 1) / (#list * 1.6)) * (L > 0.25 and L < 0.95 and 1 or 0.4)
    if score > most then best, most = c, score end
  end
  return best
end

---------------- the same theme for the other programs

local function number(c, i) return math.floor(select(i, parts_of(c)) + 0.5) end
local FORMS = {
  hex = function(c) return c end,
  hex_stripped = function(c) return c:sub(2) end,
  rgb = function(c) return ("rgb(%d, %d, %d)"):format(number(c, 1), number(c, 2), number(c, 3)) end,
  rgba = function(c, a) return ("rgba(%d, %d, %d, %s)"):format(number(c, 1), number(c, 2), number(c, 3), a or 1) end,
  red = function(c) return number(c, 1) end, green = function(c) return number(c, 2) end, blue = function(c) return number(c, 3) end,
  hsl = function(c)
    local r, g, b = number(c, 1) / 255, number(c, 2) / 255, number(c, 3) / 255
    local high, low = math.max(r, g, b), math.min(r, g, b)
    local d, l = high - low, (high + low) / 2
    local h = d == 0 and 0 or high == r and (g - b) / d % 6 or high == g and (b - r) / d + 2 or (r - g) / d + 4
    return ("hsl(%d, %d%%, %d%%)"):format(h * 60 + 0.5, (d == 0 and 0 or d / (1 - math.abs(2 * l - 1))) * 100 + 0.5, l * 100 + 0.5)
  end,
}
-- `{{colors.primary.default.hex}}`, with `dark`, `light` or `default`, and `<* for name, value in colors *>`: what
-- matugen understands, except for its conditions.
local function filled(source, p)
  local sets = { dark = p.all.dark, light = p.all.light, default = p.dark and p.all.dark or p.all.light }
  local function value(e, extra)
    local what, filter = e:match("^%s*(.-)%s*|%s*(.-)%s*$")
    what = what or e:match("^%s*(.-)%s*$")
    if what == "image" then return p.image or "" elseif what == "mode" then return p.dark and "dark" or "light" elseif what == "is_dark_mode" then return tostring(p.dark) end
    if extra and extra[what] then return extra[what] end
    local name, set, form = what:match("^colors%.([%w_]+)%.(%w+)%.([%w_]+)$")
    if not name and extra then set, form = what:match("^" .. extra.item .. "%.(%w+)%.([%w_]+)$"); name = set and extra.name end
    local c = sets[set] and sets[set][name]
    if not c or not FORMS[form] then error("a template has '{{" .. e .. "}}', which means nothing here", 0) end
    local alpha
    if filter then
      local f, k = filter:match("^([%w_]+)%s*:%s*(%-?[%d.]+)$")
      k = tonumber(k)
      if f == "set_alpha" then alpha = k
      elseif f == "lighten" then c = lighten(c, k / 100) elseif f == "darken" then c = darken(c, k / 100)
      elseif f == "set_lightness" then local _, C, h = lch(c); c = tone(h, C, k)
      else error("a template uses '| " .. filter .. "', which does not exist here", 0) end
    end
    if alpha and form == "hex" then return c .. ("%02x"):format(math.floor(alpha * 255 + 0.5)) end
    return tostring(FORMS[form](c, alpha))
  end
  source = source:gsub("<%*%s*for%s+([%w_]+)%s*,%s*([%w_]+)%s+in%s+colors%s*%*>\n?(.-)<%*%s*endfor%s*%*>\n?", function(key, item, body)
    local names, out = {}, {}
    for name in pairs(sets.default) do names[#names + 1] = name end
    table.sort(names)
    for i, name in ipairs(names) do out[i] = body:gsub("{{(.-)}}", function(e) return value(e, { [key] = name, item = item, name = name }) end) end
    return table.concat(out)
  end)
  return (source:gsub("{{(.-)}}", function(e) return value(e) end))
end

local function each(line) return "<* for name, value in colors *>\n" .. line .. "\n<* endfor *>\n" end
local GTK = {}
for line in ([[accent_color primary|accent_bg_color primary|accent_fg_color on_primary|window_bg_color surface|window_fg_color on_surface
view_bg_color surface_container_low|view_fg_color on_surface|headerbar_bg_color surface_container|headerbar_fg_color on_surface
card_bg_color surface_container|card_fg_color on_surface|popover_bg_color surface_container_high|popover_fg_color on_surface
dialog_bg_color surface_container_high|dialog_fg_color on_surface|sidebar_bg_color surface_container|sidebar_fg_color on_surface
destructive_color error|destructive_bg_color error|destructive_fg_color on_error|error_color error|warning_color warning|success_color success
theme_bg_color surface|theme_fg_color on_surface|theme_base_color surface_container_low|theme_text_color on_surface
theme_selected_bg_color primary|theme_selected_fg_color on_primary]]):gmatch("[^|\n]+") do
  local name, role = line:match("^(%S+) (%S+)$")
  GTK[#GTK + 1] = "@define-color " .. name .. " {{colors." .. role .. ".default.hex}};"
end
local function c(role) return "{{colors." .. role .. ".default.hex}}" end
-- Each one is a file of its own, that the program's config has to include: nobody's file is written over.
local READY = {
  gtk = { { "~/.config/gtk-3.0/bloodshell.css", table.concat(GTK, "\n") .. "\n" }, { "~/.config/gtk-4.0/bloodshell.css", table.concat(GTK, "\n") .. "\n" } },
  kitty = { { "~/.config/kitty/bloodshell.conf", table.concat({
    "foreground " .. c "on_surface", "background " .. c "surface", "cursor " .. c "primary", "cursor_text_color " .. c "on_primary",
    "selection_background " .. c "primary_container", "selection_foreground " .. c "on_primary_container", "url_color " .. c "tertiary",
    "active_tab_background " .. c "primary", "active_tab_foreground " .. c "on_primary", "inactive_tab_background " .. c "surface_container",
    "inactive_tab_foreground " .. c "on_surface_variant", "color0 " .. c "surface_container_high", "color8 " .. c "outline",
    "color1 " .. c "error", "color9 " .. c "error", "color2 " .. c "success", "color10 " .. c "success", "color3 " .. c "warning", "color11 " .. c "warning",
    "color4 " .. c "primary", "color12 " .. c "primary", "color5 " .. c "tertiary", "color13 " .. c "tertiary", "color6 " .. c "secondary",
    "color14 " .. c "secondary", "color7 " .. c "on_surface_variant", "color15 " .. c "on_surface" }, "\n") .. "\n" } },
  hyprland = { { "~/.config/hypr/bloodshell.conf", each "${{name}} = rgb({{value.default.hex_stripped}})" },
    { "~/.config/hypr/bloodshell.lua", "return {\n" .. each '  {{name}} = "rgb({{value.default.hex_stripped}})",' .. "}\n" } },
  sway = { { "~/.config/sway/bloodshell", each "set ${{name}} {{value.default.hex}}" } },
  css = { { "~/.config/bloodshell/colors.css", ":root {\n" .. each "  --{{name}}: {{value.default.hex}};" .. "}\n" } },
}
local function home(path) return (path:gsub("^~", env.HOME or "~")) end
local function store(to, source, p, run)
  local ok, text = pcall(filled, source, p)
  if not ok then return __inner.effect { op = "error", message = "palette: " .. to .. ": " .. text } end
  file.read(home(to), function(before)
    if before == text then return end
    file.write(home(to), text)
    if run then exec(run) end
  end)
end
local function export(p)
  for _, w in ipairs(p.write or {}) do
    if type(w) == "string" then
      if not READY[w] then
        local known = {}
        for k in pairs(READY) do known[#known + 1] = k end
        table.sort(known)
        error("palette: there is no '" .. w .. "': it is one of " .. table.concat(known, ", ") .. ", or { from = file, to = file }", 0)
      end
      for _, f in ipairs(READY[w]) do store(f[1], f[2], p) end
    else
      local from = home(w.from)
      if from:sub(1, 1) ~= "/" then from = paths.config .. "/" .. from end
      file.read(from, function(source)
        if source then store(w.to, source, p, w.run) else __inner.effect { op = "error", message = "palette: there is no file '" .. from .. "'" } end
      end)
    end
  end
end

-- palette { image = "wall.jpg", dark = true, write = { "gtk", "kitty" } }, or with `seed = "#8839ef"`: the whole theme
-- from one color. Called again it changes only what it is told. `palette.dark`, `palette.colors` and the rest can be read.
local current, turn = state { dark = true }, 0
palette = setmetatable({}, { __index = function(_, k) return current[k] end, __newindex = function() error("palette { ... } is a function", 2) end,
  __call = function(_, spec)
    for k in pairs(spec) do if k ~= "image" and k ~= "seed" and k ~= "dark" and k ~= "write" and k ~= "on_change" then error("palette: `" .. tostring(k) .. "` does not exist", 2) end end
    if spec.image then current.image = home(spec.image) end
    for _, k in ipairs { "write", "on_change", "dark" } do if spec[k] ~= nil then current[k] = spec[k] end end
    turn = turn + 1
    local mine = turn
    local function apply(seed)
      if mine ~= turn then return end
      if seed ~= current.seed or not current.all then
        local dark, bright = roles(seed)
        current.seed, current.all = seed, { dark = dark, light = bright }
      end
      local now = current.dark and current.all.dark or current.all.light
      current.colors = now
      local named = {}
      for name, role in pairs(MINE) do named[name] = now[role] end
      named.shadow = current.dark and "#00000080" or "#00000033"
      theme(named)
      export(current)
      if current.on_change then current.on_change(current) end
    end
    if spec.seed then return apply(join(parts_of(spec.seed))) end
    if spec.image then
      return image_colors(current.image, 12, function(list)
        if #list == 0 then return __inner.effect { op = "error", message = "palette: '" .. current.image .. "' cannot be read as an image" } end
        apply(seed_of(list))
      end)
    end
    if current.seed then apply(current.seed) end
  end })

---------------------------------------------------------------- kit

-- Pieces that are already finished, with the colors and the measures of the theme. They are nodes like the rest: any
-- property that is given wins over the ready one.
local function pick(n, k, default)
  local v = n[k]
  n[k] = nil
  if v == nil then return default end
  return v
end
local function fill(n, t) for k, v in pairs(t) do if n[k] == nil then n[k] = v end end; return n end
local function dressed(n)
  if n.style then __inner.dress(n) end
  return n
end
-- Its children, without the gaps that an `and` leaves.
local function inside(n)
  local top, out = 0, {}
  for k in pairs(n) do if type(k) == "number" and k > top then top = k end end
  for i = 1, top do
    if n[i] then out[#out + 1] = n[i] end
    n[i] = nil
  end
  return out
end
-- A letter of an icon font, a file, or a node.
local function sign(i, color, size)
  if i == nil or i == "" or type(i) == "table" then return i ~= "" and i or nil end
  if i:sub(1, 1) == "/" then return image { src = i, w = size, h = size } end
  return icon { i, size = size, color = color }
end

-- card { title, icon, side, ... }: a box for a group of things. `side` goes at the end of the title.
function card(n)
  n = dressed(n)
  local title, mark, side, all = pick(n, "title"), pick(n, "icon"), pick(n, "side"), inside(n)
  if title or mark or side then
    n[1] = row { gap = "gap", align = "center", sign(mark, "accent", 16), text { title or "", size = "size", weight = 700, color = "ink", grow = 1 }, side }
  end
  for _, child in ipairs(all) do n[#n + 1] = child end
  if n.on_click then fill(n, { hover_bg = "raised", cursor = "pointer", animate = 120 }) end
  return col(fill(n, { bg = "surface", radius = "radius", pad = "gap_l", gap = "gap" }))
end

-- action { "Save", icon, kind = "accent" | "soft" | "danger" | "plain", busy, disabled, on_click }
local KINDS = { accent = { "accent", "on_accent" }, soft = { "raised", "ink" }, danger = { "danger", "on_danger" }, plain = { "transparent", "accent" } }
function action(n)
  n = dressed(n)
  local kind = pick(n, "kind", "soft")
  local look = KINDS[kind] or error("the `kind` of an action is accent, soft, danger or plain, not '" .. tostring(kind) .. "'", 2)
  local label, mark, busy, off = pick(n, "text", n[1]), pick(n, "icon"), pick(n, "busy"), pick(n, "disabled")
  local color = pick(n, "color", look[2])
  if type(n[1]) ~= "table" then n[1] = nil end
  if type(label) == "table" then label = nil end
  local all = inside(n)
  n[1] = busy and spinner { size = 14, color = color } or sign(mark, color, 14)
  n[#n + 1] = label and text { label, size = "size", weight = 600, color = color } or nil
  for _, child in ipairs(all) do n[#n + 1] = child end
  if off or busy then n.on_click, n.opacity, n.cursor = nil, n.opacity or off and 0.45 or nil, "default" end
  if n.on_click then fill(n, { hover_bg = kind == "plain" and "raised" or mix(look[1], look[2], 0.1), press_bg = mix(kind == "plain" and "raised" or look[1], look[2], 0.2) }) end
  return button(fill(n, { h = 32, pad_x = 14, radius = "radius", gap = 6, bg = look[1], animate = 100 }))
end

-- chip { "21°", icon, on, on_click }: what goes in a bar.
function chip(n)
  if type(n) ~= "table" then n = { n } end
  n = dressed(n)
  local label, mark, on = pick(n, "text"), pick(n, "icon"), pick(n, "on")
  local color = pick(n, "color", on and "on_soft" or "ink")
  local all = inside(n)
  n[1] = sign(mark, color, 14)
  if label ~= nil then table.insert(all, 1, label) end
  for _, child in ipairs(all) do
    n[#n + 1] = type(child) == "table" and child or child ~= "" and child and text { tostring(child), size = "size", color = color } or nil
  end
  if n.on_click then fill(n, { hover_bg = "raised", cursor = "pointer" }) end
  return row(fill(n, { h = 24, pad_x = "gap", gap = 6, radius = "radius_s", align = "center", bg = on and "soft" or nil, animate = 100 }))
end

-- tile { "Wi-Fi", detail = "home", icon, on, on_click, on_more }: a big button that is on or off.
function tile(n)
  n = dressed(n)
  local label, detail, mark, on, more = pick(n, "text", n[1]), pick(n, "detail"), pick(n, "icon"), pick(n, "on"), pick(n, "on_more")
  if type(n[1]) ~= "table" then n[1] = nil end
  if type(label) == "table" then label = nil end
  local color = pick(n, "color", on and "on_accent" or "ink")
  local all = inside(n)
  n[1] = sign(mark, color, 18)
  n[#n + 1] = col { grow = 1, w = 0, justify = "center", label and text { label, size = "size", weight = 600, color = color } or nil,
    detail and detail ~= "" and text { detail, size = "size_s", color = on and "on_accent/75" or "muted" } or nil }
  for _, child in ipairs(all) do n[#n + 1] = child end
  if more then n[#n + 1] = button { w = 24, h = 24, radius = 12, hover_bg = color .. "/15", on_click = more, text { "›", size = 16, color = color } } end
  if n.on_click then fill(n, { hover_bg = on and mix("accent", "on_accent", 0.1) or mix("raised", "ink", 0.08), cursor = "pointer" }) end
  return row(fill(n, { h = 52, pad_x = 14, gap = 12, radius = "radius_l", align = "center", bg = on and "accent" or "raised", animate = 140 }))
end

local function entry(n, high)
  n = dressed(n)
  local label, help, wrong, wide, grow, key = pick(n, "label"), pick(n, "help"), pick(n, "error"), pick(n, "w"), pick(n, "grow"), n.key
  if wrong == "" then wrong = nil end
  n.w_frac = 1
  local box = input(fill(n, { h = high, pad_x = 10, bg = "bg", radius = "radius_s", border = wrong and "danger" or "line", hover_border = "muted",
    color = "ink", size = "size", placeholder_color = "muted", selection_color = "accent/40", cursor = "text" }))
  return col { key = key and key .. "-field", gap = "gap_s", w = wide, grow = grow, align = "stretch",
    label and text { label, size = "size_s", weight = 600, color = "muted" } or nil, box,
    (wrong or help) and text { wrong or help, size = "size_s", lines = 3, color = wrong and "danger" or "muted" } or nil }
end
-- field { label, help, error, ... } and textarea { lines, ... }: an `input` with its label.
function field(n) return entry(n, 34) end
function textarea(n)
  n.multiline = true
  return entry(fill(n, { lines = 4, pad_y = 8 }))
end

-- setting { "Night light", help, control }: what it is on one side, and what changes it on the other.
function setting(n)
  n = dressed(n)
  local label, help = pick(n, "text"), pick(n, "help")
  if label == nil and type(n[1]) ~= "table" then label = table.remove(n, 1) end
  local all = inside(n)
  n[1] = col { grow = 1, w = 0, text { label or "", size = "size", color = "ink" }, help and text { help, size = "size_s", lines = 3, color = "muted" } or nil }
  for _, child in ipairs(all) do n[#n + 1] = child end
  return row(fill(n, { min_h = 36, gap = "gap_l", align = "center" }))
end

-- choices { options = { "a", { "b", "Another" } }, value, on_choose = f(value) }: one of a few.
function choices(n)
  n = dressed(n)
  local options, value, choose = pick(n, "options", {}), pick(n, "value"), pick(n, "on_choose")
  for i, o in ipairs(options) do
    local v, label = o, o
    if type(o) == "table" then v, label = o[1], o[2] or o[1] end
    local on = v == value
    n[i] = button { key = tostring(v), h = 28, pad_x = 12, radius = 14, bg = on and "accent" or "raised", hover_bg = not on and mix("raised", "ink", 0.1) or nil, animate = 120,
      on_click = choose and function() choose(v) end, text { label, size = "size", weight = on and 600 or 400, color = on and "on_accent" or "ink" } }
  end
  return row(fill(n, { gap = 6, wrap = true }))
end

---------------- windows

local function call(v, ...) if type(v) == "function" then return v(...) end; return v end

-- menu { name, anchor_to, visible, items, on_close }: a `popup` with a list, that the arrows go through too. Each item is
-- { "Label", icon, detail, on, danger, disabled, stay, on_click }, "-" for a line, or a node.
function menu(spec)
  local items, at = pick(spec, "items", {}), state { on = 0 }
  local function run(item)
    if type(item) ~= "table" or item.t or item.disabled or not item.on_click then return end
    if not item.stay and spec.on_close then spec.on_close() end
    item.on_click()
  end
  local visible = spec.visible
  spec.visible = function(m)
    local open = visible == nil or call(visible, m)
    if not open then at.on = 0 end
    return open
  end
  local head = pick(spec, "head")
  spec.view = function(m)
    local n = { bg = "surface", radius = "radius", pad = 6, gap = 2, border = "line", align = "stretch", min_w = 160 }
    if head then n[1] = call(head, m) end
    for i, item in ipairs(call(items, m)) do
      local out = item
      if item == "-" then out = row { h = 9, align = "center", pad_x = 6, row { h = 1, grow = 1, bg = "line" } }
      elseif type(item) ~= "table" then out = row { pad_x = 10, h = 26, align = "center", text { item, size = "size_s", weight = 700, color = "muted" } }
      elseif not item.t then
        local color = item.danger and "danger" or "ink"
        out = row { h = 32, pad_x = 10, gap = 10, radius = "radius_s", align = "center", bg = at.on == i and "raised" or nil, opacity = item.disabled and 0.45 or nil,
          hover_bg = not item.disabled and item.on_click and "raised" or nil, cursor = item.on_click and "pointer" or nil, on_click = function() run(item) end,
          sign(item.icon, color, 15), text { item[1] or "", size = "size", color = color, grow = 1 },
          item.detail and text { item.detail, size = "size_s", color = "muted" } or nil,
          item.on ~= nil and text { item.on and "✓" or " ", w = 14, size = "size", color = "accent" } or nil }
      end
      n[#n + 1] = out
    end
    return col(n)
  end
  local other = spec.on_key
  spec.on_key = function(key, typed)
    local list = call(items)
    if key == "Escape" then if spec.on_close then spec.on_close() end
    elseif key == "Down" or key == "Up" then
      local step, i = key == "Down" and 1 or -1, at.on
      for _ = 1, #list do
        i = (i + step - (i == 0 and step == -1 and -1 or 0) - 1) % #list + 1
        if type(list[i]) == "table" and list[i].on_click and not list[i].disabled then at.on = i; break end
      end
    elseif key == "Return" and at.on > 0 then run(list[at.on])
    elseif other then other(key, typed) end
  end
  return popup(fill(spec, { keyboard = true, offset = 6 }))
end

-- dialog { name, title, text, view, actions = { { "Delete", kind = "danger", on_click = f } }, visible, on_close }: a
-- question over everything else. The last action is the one of Enter.
function dialog(spec)
  local title, words, view, actions, wide = pick(spec, "title"), pick(spec, "text"), spec.view, pick(spec, "actions", {}), pick(spec, "width", 360)
  local function close() if spec.on_close then spec.on_close() end end
  local function run(a) if not a.stay then close() end; if a.on_click then a.on_click() end end
  spec.view = function(m)
    local buttons = { gap = "gap", justify = "end" }
    for i, a in ipairs(call(actions, m)) do
      buttons[i] = action { a[1], icon = a.icon, kind = a.kind or "plain", disabled = a.disabled, on_click = function() run(a) end }
    end
    local head, body = call(title, m), call(words, m)
    return row { w_frac = 1, h_frac = 1, align = "center", justify = "center", bg = "#00000073", on_click = close,
      col { w = wide, pad = 20, gap = "gap_l", radius = "radius_l", bg = "surface", align = "stretch", on_click = function() end, cursor = "default",
        enter = { opacity = 0, y = 12 }, animate = 160,
        head and text { head, size = "size_l", weight = 700, color = "ink", lines = 3 } or nil,
        body and text { body, size = "size", lines = 12, color = "muted" } or nil,
        view and view(m) or nil, #buttons > 0 and row(buttons) or nil } }
  end
  local other = spec.on_key
  spec.on_key = function(key, typed)
    if key == "Escape" then return close() end
    local list = call(actions)
    if key == "Return" and #list > 0 and not list[#list].disabled then return run(list[#list]) end
    if other then other(key, typed) end
  end
  return overlay(fill(spec, { anchor = { "top", "bottom", "left", "right" }, keyboard = "exclusive" }))
end

---------------------------------------------------------------- tip

local tip = state { key = "", text = "", open = false }
local waiting
popup { name = "tooltip", offset = 6, anchor_to = function() return tip.key end, visible = function() return tip.open end, view = function()
  return row { bg = "raised", radius = "radius_s", border = "line", pad_x = 8, pad_y = 4, max_w = 320, text { tip.text, size = "size_s", color = "ink", lines = 6 } }
end }
-- tooltip { "What it is", node }: some words that appear when the pointer stays on it.
function tooltip(n)
  local words = table.remove(n, 1)
  if type(words) ~= "string" and type(words) ~= "number" then error('tooltip { "words", node }', 2) end
  n.key = n.key or "tip:" .. words
  local other = n.on_hover
  n.on_hover = function(on)
    if waiting then waiting:stop(); waiting = nil end
    if on then
      waiting = timer(tip.open and 60 or 500, function() waiting = nil; tip.key, tip.text, tip.open = n.key, tostring(words), true end)
    else tip.open = false end
    if other then other(on) end
  end
  return row(n)
end

---------------------------------------------------------------- bus

local effect, outside, release = __inner.effect, __inner.outside, __inner.release

dbus = {}
local PROPS, followed = "org.freedesktop.DBus.Properties", 0
local function send(bus, method, e) effect { op = "call", service = "dbus." .. bus, method = method, args = { e } } end

-- dbus.system(name, path, interface) and dbus.session(...): an object of another program. Nothing is asked until it is
-- used. Without a path it is the name with slashes, which is what most of them use.
local function object(bus, dest, path, iface)
  path = path or "/" .. dest:gsub("%.", "/"):gsub("-", "_")
  local known = {}
  -- call("Method", { arguments, sig = "types" }, f(reply, error)): one value comes alone, several in a list.
  function known.call(member, args, f)
    if type(args) == "function" then args, f = {}, args end
    args = args or {}
    local id
    id = outside(function(all, why, name)
      release(id)
      -- An error that nobody waits for is still seen.
      if not f then return all or effect { op = "error", message = "dbus: " .. dest .. " " .. member .. ": " .. why } end
      if not all then return f(nil, why, name) end
      if #all > 1 then f(all) elseif all[1] == nil then f(true) else f(all[1]) end
    end)
    local values = {}
    for i, v in ipairs(args) do values[i] = v end
    send(bus, "call", { handler = id, dest = dest, path = path, iface = args.interface or iface, member = member, sig = args.sig, args = values, ms = args.ms and __inner.span(args.ms) })
  end
  -- on("Signal", f(...)). "*" hears all of them, with the name first.
  function known.on(member, f)
    local all = member == "*"
    local id = outside(function(kind, name, args)
      if kind ~= "signal" then return end
      if all then f(name, unpack(args)) else f(unpack(args)) end
    end)
    send(bus, "watch", { handler = id, dest = dest, path = path, iface = iface, member = not all and member or nil })
    return { stop = function()
      if not id then return end
      send(bus, "stop", { handler = id })
      release(id)
      id = nil
    end }
  end
  function known.get(name, f) known.call("Get", { iface or dest, name, sig = "ss", interface = PROPS }, f) end
  function known.set(name, value, sig, f)
    known.call("Set", { iface or dest, name, sig and { sig = sig, value = value } or value, sig = "ssv", interface = PROPS }, f)
  end
  function known.at(other, face) return object(bus, dest, other, face or iface) end

  -- `available` and `props` are a service: they are followed while somebody reads them.
  local live
  local function follow()
    if live then return live end
    local ear
    followed = followed + 1
    live = __inner.own {
      name = "dbus " .. dest .. " " .. path .. " " .. followed, loose = true,
      defaults = { available = false, all = {} },
      start = function(self)
        local function put(values)
          local all = {}
          for k, v in pairs(self.all) do all[k] = v end
          for k, v in pairs(values) do all[k] = v; self["." .. k] = v end
          self.all = all
        end
        ear = outside(function(kind, member, args)
          if kind == "owner" then
            self.available = member
            if member then
              known.call("GetAll", { iface or dest, sig = "s", interface = PROPS }, function(all) if all and all ~= true then put(all) end end)
            else
              for k in pairs(self.all) do self["." .. k] = nil end
              self.all = {}
            end
          elseif kind == "signal" and args[1] == (iface or dest) then
            put(args[2] or {})
            for _, name in ipairs(args[3] or {}) do known.get(name, function(v) if v ~= nil then put { [name] = v } end end) end
          end
        end)
        send(bus, "watch", { handler = ear, dest = dest, path = path, iface = PROPS, member = "PropertiesChanged" })
      end,
      stop = function(self)
        send(bus, "stop", { handler = ear })
        release(ear)
        self.available = false
      end,
    }
    return live
  end
  -- props.Name is one of them, and props() all of them in a table.
  known.props = setmetatable({}, {
    __index = function(_, k) return follow()["." .. k] end,
    __call = function() return follow().all end,
    __newindex = function(_, k) error("to change '" .. tostring(k) .. "', use set", 2) end,
  })
  function known.keep() follow().keep() end
  return setmetatable({}, {
    __index = function(_, k) if k == "available" then return follow().available end; return known[k] end,
    __newindex = function(_, k) error("dbus: " .. tostring(k) .. " is read-only", 2) end,
  })
end
function dbus.system(dest, path, interface) return object("system", dest, path, interface) end
function dbus.session(dest, path, interface) return object("session", dest, path, interface) end

local function escape(s) return (tostring(s):gsub("[&<>\"]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" })) end
-- "sa{sv}" as { "s", "a{sv}" }.
local function types(sig)
  local out, at = {}, 1
  while at <= #sig do
    local from, depth = at, 0
    while sig:sub(at, at) == "a" do at = at + 1 end
    repeat
      local c = sig:sub(at, at)
      depth = depth + ((c == "(" or c == "{") and 1 or (c == ")" or c == "}") and -1 or 0)
      at = at + 1
    until depth <= 0 or at > #sig
    out[#out + 1] = sig:sub(from, at - 1)
  end
  return out
end

-- dbus.serve { name, path, interface, methods = { Hello = { takes = "s", gives = "s", run = f } }, props = { ... } }:
-- the other way around, other programs ask here. What `run` returns is the answer, and `nil, "why"` an error.
function dbus.serve(spec)
  local bus = spec.bus or "session"
  local path = spec.path or "/" .. spec.name:gsub("%.", "/"):gsub("-", "_")
  local face, methods, props = spec.interface or spec.name, spec.methods or {}, {}
  for k, v in pairs(spec.props or {}) do props[k] = v end
  local now = state { owned = false }
  local function introspect()
    local out = { '<node><interface name="' .. escape(face) .. '">' }
    for name, m in pairs(methods) do
      out[#out + 1] = '<method name="' .. escape(name) .. '">'
      if type(m) == "table" then
        for _, t in ipairs(types(m.takes or "")) do out[#out + 1] = '<arg direction="in" type="' .. escape(t) .. '"/>' end
        for _, t in ipairs(types(m.gives or "")) do out[#out + 1] = '<arg direction="out" type="' .. escape(t) .. '"/>' end
      end
      out[#out + 1] = "</method>"
    end
    return table.concat(out) .. "</interface></node>"
  end
  local id
  id = outside(function(kind, member, args, from, token)
    if kind == "name" then now.owned = member; return end
    if kind ~= "call" then return end
    local function answer(sig, ...) send(bus, "answer", { token = token, sig = sig, args = { ... } }) end
    local function refuse(why, name) send(bus, "answer", { token = token, error = name or "org.freedesktop.DBus.Error.Failed", why = tostring(why) }) end
    local m = methods[member]
    if from == "org.freedesktop.DBus.Introspectable" then return answer("s", introspect()) end
    if from == PROPS then
      if member == "GetAll" then return answer("a{sv}", props) end
      if member == "Get" and props[args[2]] ~= nil then return answer("v", props[args[2]]) end
      return refuse("it cannot be read or changed", "org.freedesktop.DBus.Error.InvalidArgs")
    end
    if not m or from ~= "" and from ~= face then return refuse("there is no " .. member, "org.freedesktop.DBus.Error.UnknownMethod") end
    local run, takes = m, nil
    if type(m) == "table" then run, takes = m.run, m.takes end
    if takes and #args ~= #types(takes) then return refuse(member .. " expects " .. takes, "org.freedesktop.DBus.Error.InvalidArgs") end
    local out = { pcall(run, unpack(args)) }
    if not out[1] then
      effect { op = "error", message = tostring(out[2]) }
      return refuse(out[2])
    end
    if out[2] == nil and out[3] ~= nil then return refuse(out[3]) end
    answer(type(m) == "table" and m.gives or nil, unpack(out, 2))
  end)
  send(bus, "serve", { handler = id, name = spec.name, path = path })
  local self = {}
  function self.emit(member, args)
    args = args or {}
    local values = {}
    for i, v in ipairs(args) do values[i] = v end
    send(bus, "emit", { path = path, iface = face, member = member, sig = args.sig, args = values })
  end
  -- change { Name = value }: a new value, that whoever follows it hears about.
  function self.change(values)
    for k, v in pairs(values) do props[k] = v end
    send(bus, "emit", { path = path, iface = PROPS, member = "PropertiesChanged", sig = "sa{sv}as", args = { face, values, {} } })
  end
  function self.stop()
    if not id then return end
    send(bus, "stop", { handler = id })
    release(id)
    id, now.owned = nil, false
  end
  return setmetatable({}, { __index = function(_, k) if k == "owned" then return now.owned end; return self[k] end })
end

---------------------------------------------------------------- web

http = {}

-- A value inside the options that curl reads: it goes through its input, so no other program sees it in the list of
-- processes, where the arguments are.
local function quoted(v)
  v = tostring(v)
  if v:find("%z") then error("http: a zero inside a text", 0) end
  return '"' .. v:gsub('[\\"\n\r\t]', { ["\\"] = "\\\\", ['"'] = '\\"', ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }) .. '"'
end
local function hexed(c) return string.format("%%%02X", c:byte()) end
-- http.escape("a b&c") for what goes inside an address.
function http.escape(s) return (tostring(s):gsub("[^%w%-._~]", hexed)) end
-- http.query { q = "a b", n = 2 }: "n=2&q=a%20b", in order.
function http.query(t)
  local names, out = {}, {}
  for k in pairs(t) do names[#names + 1] = tostring(k) end
  table.sort(names)
  for _, k in ipairs(names) do out[#out + 1] = http.escape(k) .. "=" .. http.escape(t[k]) end
  return table.concat(out, "&")
end

-- The headers come before the body, one block for each redirection; the last one is the good one.
local function split(out, size)
  local headers = {}
  for line in out:sub(1, size):gmatch("([^\r\n]*)\r?\n") do
    if line:find("^HTTP/") then headers = {} end
    local k, v = line:match("^([^:]+):%s*(.-)%s*$")
    if k then headers[k:lower()] = headers[k:lower()] and headers[k:lower()] .. ", " .. v or v end
  end
  return headers, out:sub(size + 1)
end

-- `json` is read only if somebody asks for it.
local lazy = { __index = function(r, k)
  if k ~= "json" then return nil end
  local v = json.decode(rawget(r, "text") or "")
  rawset(r, "json", v)
  return v
end }

-- http.request { url, method, headers, query, json, form, body, timeout, save, on_line, run = f(reply) }
-- `reply` has ok, status, text, json, headers and error. Returns something with stop().
function http.request(spec)
  local url = spec.url
  if type(url) ~= "string" or not url:find("^https?://[^%s%c]+$") then error("http: '" .. tostring(url) .. "' is not an address: it starts with http:// or https://", 2) end
  if spec.query then url = url .. (url:find("?", 1, true) and "&" or "?") .. http.query(spec.query) end
  local headers = {}
  for k, v in pairs(spec.headers or {}) do headers[k] = tostring(v) end
  local body = spec.body
  local function default(name, value)
    for k in pairs(headers) do if k:lower() == name:lower() then return end end
    headers[name] = value
  end
  if spec.json ~= nil then
    body = json.encode(spec.json)
    default("Content-Type", "application/json")
  elseif spec.form then body = http.query(spec.form) end
  local options = { "url = " .. quoted(url) }
  if spec.method then options[#options + 1] = "request = " .. quoted(spec.method:upper()) end
  if body then
    if not spec.json and not spec.form then default("Content-Type", "application/octet-stream") end
    options[#options + 1] = "data-raw = " .. quoted(body)
  end
  for k, v in pairs(headers) do
    if (k .. v):find("[\r\n]") then error("http: a header has a line break", 2) end
    options[#options + 1] = "header = " .. quoted(v == "" and k .. ";" or k .. ": " .. v)
  end
  local seconds = spec.timeout and __inner.span(spec.timeout) / 1000 or not spec.on_line and 30 or nil
  local cmd = { "curl", "-q", "--config", "-", "--silent", "--show-error", "--globoff", "--compressed", "--suppress-connect-headers",
    "--proto", "=http,https", "--proto-redir", "=http,https", "--connect-timeout", "15", "--write-out", "%{stderr}\n%{http_code} %{size_header}" }
  local function option(...) for _, v in ipairs { ... } do cmd[#cmd + 1] = v end end
  -- `follow` is for the ones that are only allowed some addresses: each one is looked at before going there.
  if not spec.follow then option("--location", "--max-redirs", "10") end
  if seconds then option("--max-time", string.format("%.3f", seconds)) end
  if spec.save then option("--output", spec.save, "--create-dirs") end
  if spec.on_line then option("--no-buffer") else option("--dump-header", "-") end
  local job
  job = spawn { cmd = cmd, input = table.concat(options, "\n"), on_line = spec.on_line, on_exit = function(out, code, err)
    local notes, status, size = (err or ""):match("^(.-)\n?(%d+) (%d+)%s*$")
    local reply = setmetatable({ status = tonumber(status) or 0, headers = {}, text = "" }, lazy)
    if not spec.on_line then reply.headers, reply.text = split(out, tonumber(size) or 0) end
    if code ~= 0 then
      reply.error = code == 127 and "curl is not installed" or (notes or err or ""):gsub("^curl: %(%d+%) ", ""):gsub("%s+$", "")
      if reply.error == "" then reply.error = "curl ended with " .. tostring(code) end
    elseif reply.status >= 400 then reply.error = "the server answered " .. reply.status end
    reply.ok = code == 0 and reply.status >= 200 and reply.status < 300
    if spec.follow and code == 0 and reply.status >= 300 and reply.status < 400 and reply.headers.location then return spec.follow(reply, job) end
    if spec.run and not job.stopped then spec.run(reply) end
  end }
  return { stop = function() job.stopped = true; job:signal() end }
end

local function short(ask, method, url, options, f)
  if type(options) == "function" then options, f = {}, options end
  local spec = {}
  for k, v in pairs(options or {}) do spec[k] = v end
  spec.url, spec.run = url, f or spec.run
  spec.method = spec.method or method
  return ask(spec)
end
-- http.get(url, options, f(reply)), and the same with post, put, patch and delete. The options are the ones of request.
function http.get(url, options, f) return short(http.request, nil, url, options, f) end
function http.post(url, options, f) return short(http.request, "POST", url, options, f) end
function http.put(url, options, f) return short(http.request, "PUT", url, options, f) end
function http.patch(url, options, f) return short(http.request, "PATCH", url, options, f) end
function http.delete(url, options, f) return short(http.request, "DELETE", url, options, f) end

-- http.file(url): the path of a file that is brought once, or nil until it is here. In a view it appears by itself.
local files = state {}
local function named(url)
  local a, b = 5381, 52711
  for i = 1, #url do
    local c = url:byte(i)
    a, b = (a * 33 + c) % 4294967296, (b * 31 + c) % 4294967296
  end
  return string.format("%08x%08x", a, b) .. (url:match("^[^?#]*(%.%w%w%w?%w?)$") or url:match("^[^?#]*(%.%w%w%w?%w?)[?#]") or "")
end
function http.file(url)
  if not url or url == "" then return end
  local path = files[url]
  if path == nil then
    path = paths.cache .. "/http/" .. named(url)
    if __read(path) then files[url] = path; return path end
    files[url] = false
    http.get(url, { save = path .. ".part" }, function(r)
      if not r.ok then return end
      exec({ "mv", "-f", path .. ".part", path }, function(_, code) if code == 0 then files[url] = path end end)
    end)
    return nil
  end
  return path or nil
end


---------------------------------------------------------------- keys

-- What only niri has: its events as they come, its questions and its actions.
do
  local function talk(text, f)
    if not env.NIRI_SOCKET then return end
    socket { path = env.NIRI_SOCKET, on_open = function(self) self:write(text .. "\n") end, on_line = function(line, self)
      self:close()
      if f then f(line) end
    end }
  end
  local function mode(value)
    if value == "auto" then return "Automatic" end
    local w, h, hz = tostring(value):match("^(%d+)x(%d+)@?([%d%.]*)$")
    if not w then return nil end
    return { Specific = { width = tonumber(w), height = tonumber(h), refresh = hz ~= "" and tonumber(hz) or nil } }
  end
  local link
  niri = service {
    name = "niri", defaults = { available = false, overview = false },
    start = function(self)
      if not env.NIRI_SOCKET then return end
      link = socket {
        path = env.NIRI_SOCKET,
        on_open = function(s) s:write('"EventStream"\n') end,
        on_line = function(line)
          for name, data in pairs(json.decode(line) or {}) do
            if name == "Ok" then self.available = true elseif name == "Err" then self.emit("error", data) else
              if name == "OverviewOpenedOrClosed" then self.overview = data.is_open end
              self.emit(name, data)
            end
          end
        end,
        on_close = function() self.available = false end,
      }
    end,
    stop = function(self)
      if link then link:close(); link = nil end
      self.available = false
    end,
    methods = {
      -- query("Outputs", f(answer))
      query = function(_, what, f)
        talk('"' .. what .. '"', function(line)
          local r = json.decode(line) or {}
          local _, v = next(type(r.Ok) == "table" and r.Ok or {})
          f(v, r.Err)
        end)
      end,
      -- action("FocusColumnLeft"), action("SwitchLayout", { layout = "Next" })
      action = function(self, name, args)
        talk('{"Action":{"' .. name .. '":' .. (args and next(args) and json.encode(args) or "{}") .. "}}", function(line)
          local r = json.decode(line) or {}
          if r.Err then self.emit("error", r.Err) end
        end)
      end,
      -- output("eDP-1", "off"), output("eDP-1", { scale = 1.25 }), output("eDP-1", { mode = "1920x1200@60" }),
      -- output("eDP-1", { mode = "auto" }), output("eDP-1", { position = { x = 0, y = 0 } }), output("eDP-1", { position = "auto" })
      output = function(self, name, action, f)
        local a
        if action == "on" or action == "off" then a = action == "on" and "On" or "Off"
        elseif type(action) == "table" then
          if action.scale ~= nil then
            local v = action.scale == "auto" and "Automatic" or { Specific = action.scale }
            a = { Scale = { scale = v } }
          elseif action.mode ~= nil then
            local v = mode(action.mode)
            a = v and { Mode = { mode = v } }
          elseif action.position ~= nil then
            local p = action.position
            local v = p == "auto" and "Automatic" or (type(p) == "table" and { Specific = { x = p.x or 0, y = p.y or 0 } })
            a = v and { Position = { position = v } }
          end
        end
        if not a or type(name) ~= "string" or not name:match("^[%w%._-]+$") then
          local why = "niri.output wants an output name and on, off, { scale }, { mode } or { position }"
          self.emit("error", why)
          if f then f(false, why) end
          return
        end
        talk(json.encode({ Output = { output = name, action = a } }), function(line)
          local r = json.decode(line) or {}
          if r.Err then self.emit("error", r.Err) end
          if f then f(r.Ok ~= nil, r.Err) end
        end)
      end,
    },
  }
end

-- The layout of the keyboard, the same in Hyprland, Sway and niri.
do
  -- "Spanish (Latin American)" is `latam`: the list comes with the layouts, on every system.
  local codes, names
  local function learn(done)
    if codes then return done() end
    file.read("/usr/share/X11/xkb/rules/evdev.lst", function(text)
      codes, names = {}, {}
      local part
      for line in (text or ""):gmatch("[^\n]+") do
        part = line:match("^! (%w+)") or part
        local code, name = line:match("^%s+(%S+)%s+(.+)$")
        if part == "layout" and code then
          codes[name], names[code] = code, name
        elseif part == "variant" and code then
          local layout, full = name:match("^(%w+): (.+)$")
          if full and not codes[full] then codes[full] = layout end
        end
      end
      done()
    end)
  end

  local function find()
    local desktop = (env.XDG_CURRENT_DESKTOP or ""):lower()
    local all = { { "hyprland", env.HYPRLAND_INSTANCE_SIGNATURE }, { "niri", env.NIRI_SOCKET }, { "sway", env.SWAYSOCK } }
    for _, c in ipairs(all) do if c[2] and desktop:find(c[1], 1, true) then return c[1] end end
    for _, c in ipairs(all) do if c[2] then return c[1] end end
  end
  local HOW = {}
  -- ask(f(names, index)), and the events after which it has to be asked again.
  function HOW.sway()
    return {
      ask = function(f)
        sway.query("get_inputs", function(list)
          for _, d in ipairs(list or {}) do
            if d.type == "keyboard" and #(d.xkb_layout_names or {}) > 0 then return f(d.xkb_layout_names, (d.xkb_active_layout_index or 0) + 1) end
          end
        end)
      end,
      hear = function(again)
        return { sway.on("input", function(e) if e.change ~= "libinput_config" then again() end end) }
      end,
      go = function(to) sway.command("input type:keyboard xkb_switch_layout " .. to) end,
    }
  end
  function HOW.hyprland()
    return {
      ask = function(f)
        hypr.query("j/devices", function(text)
          local all = (json.decode(text) or {}).keyboards or {}
          local main = all[1]
          for _, d in ipairs(all) do if d.main then main = d end end
          if not main then return end
          local list, at = {}, main.active_layout_index and main.active_layout_index + 1
          for code in (main.layout or ""):gmatch("[^,%s]+") do list[#list + 1] = names[code] or code end
          for i, name in ipairs(list) do if not at and name == main.active_keymap then at = i end end
          at = at or 1
          -- It says the whole name, with the variant.
          list[at] = main.active_keymap or list[at]
          f(list, at)
        end)
      end,
      hear = function(again) return { hypr.on("activelayout", again), hypr.on("configreloaded", again) } end,
      go = function(to) hypr.query("switchxkblayout all " .. to, function() end) end,
    }
  end
  function HOW.niri()
    local list = {}
    return {
      ask = function(f) niri.query("KeyboardLayouts", function(v) if v then list = v.names; f(list, v.current_idx + 1) end end) end,
      hear = function(_, set)
        return {
          niri.on("KeyboardLayoutsChanged", function(e) list = e.keyboard_layouts.names; set(list, e.keyboard_layouts.current_idx + 1) end),
          niri.on("KeyboardLayoutSwitched", function(e) set(list, e.idx + 1) end),
        }
      end,
      go = function(to) niri.action("SwitchLayout", { layout = to == "next" and "Next" or to == "prev" and "Prev" or { Index = to } }) end,
    }
  end

  local how, ears
  local function go(to)
    how = how or HOW[find() or ""] and HOW[find()]()
    if how then how.go(to) end
  end
  keyboard = service {
    name = "keyboard", defaults = { available = false, layout = "", code = "", index = 1, layouts = {} },
    start = function(self)
      local kind = find()
      if not kind then return end
      how = HOW[kind]()
      local function set(list, at)
        if not ears then return end
        local out = {}
        for i, name in ipairs(list) do out[i] = { name = name, code = codes[name] or name:sub(1, 2):lower() } end
        local now = out[at] or { name = "", code = "" }
        self.available, self.layouts, self.index, self.layout, self.code = #out > 0, out, at, now.name, now.code
      end
      ears = {}
      learn(function()
        if not ears then return end
        local function again() how.ask(set) end
        ears = how.hear(again, set)
        again()
      end)
    end,
    stop = function()
      for _, e in ipairs(ears or {}) do e.stop() end
      ears = nil
    end,
    methods = {
      next = function() go("next") end,
      previous = function() go("prev") end,
      set = function(_, i) go(i - 1) end,
    },
  }
end
