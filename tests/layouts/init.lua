local ui = state { on = true }
local seen = {}
window { name = "bar", anchor = { "top" }, width = 200, height = 20, visible = function() return ui.on end, view = function()
  local all = {}
  for i, l in ipairs(keyboard.layouts) do all[i] = l.code end
  seen.keyboard = tostring(keyboard.available) .. " " .. keyboard.index .. " " .. keyboard.code .. " " .. keyboard.layout .. " " .. table.concat(all, ",")
  seen.locks = tostring(system.caps_lock) .. " " .. tostring(system.num_lock)
  return text { keyboard.code }
end }
ipc.on("t", "get", function(what) return seen[what] end)
ipc.on("t", "show", function(on) ui.on = on == "1" end)
ipc.on("t", "go", function(what, i) keyboard[what](tonumber(i)) end)
ipc.on("t", "action", function(name) niri.action(name) end)
local out = ""
ipc.on("t", "query", function(name) niri.query(name, function(v, why) out = why or json.encode(v) end) end)
ipc.on("t", "answer", function() return out end)
ipc.on("t", "output", function(spec) niri.output("eDP-1", json.decode(spec), function(ok, err) out = ok and "ok" or err end) end)
