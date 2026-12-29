-- Wer hängt an wem? Rechnet nur mit dem, was cables.lua gelesen hat.
local L = require("lang")
local Net = {}

-- Teil des Klassennamens, Name auf der Karte, Aufgabe. Die Aufgabe bestimmt die Farbe (siehe TASK in main.lua).
local KNOWN = {
  { "Reactor", L"Reaktor", "high" }, { "Substation", L"Umspannwerk", "medium" }, { "MVSwitchgear", L"Schaltanlage", "medium" },
  { "Transformer", L"Trafo", "power" }, { "CryoPlant", L"Kryo-Anlage", "cooling" }, { "CoolingTower", L"Kühlturm", "cooling" },
  { "WaterFilter", L"Vorfilter", "water" }, { "WaterTreatment", L"Enthärtung", "water" }, { "ReverseOsmosis", L"Osmose", "water" },
  { "DCTNetworkHub", L"Netzwerk-Anschluss", "data" }, { "DCTWaterMain", L"Wasseranschluss", "water" }, { "DCTSewer", L"Abwasserkanal", "drain" },
  { "Workstation", L"Schreibtisch", "desk" }, { "ServerWorkbench", L"Werkbank", "bench" }, { "BotHub", L"Roboter-Hub", "robot" },
}
-- Aufgabe eines Geräts, das hier nicht steht: nach dem, was es außer Strom und Netzwerk an Buchsen hat
local BY_PORT = { { 6, "high" }, { 7, "medium" }, { 5, "cooling" }, { 3, "water" }, { 4, "drain" } }
local STACK = { "Distributor", "NetworkSwitch", "Switch%d", "Manifold", "Collector", "Combiner", "PowerStrip" }

local function add(t, key, v) t[key] = t[key] or {}; table.insert(t[key], v) end

local function sort_key(name) return (name:lower():gsub("%d+", function(d) return string.rep("0", 12 - #d) .. d end)) end

-- c: Ergebnis von Cables.read. rack_names: Schlüssel -> Name aller Racks.
-- groups: { nodes, racks, label, look, task }. look: "tower" (Verteiler) oder "machine" (alles andere mit Leitungen)
-- titles: Klassenname -> Name, den das Spiel dem Bauteil gibt.
function Net.build(c, rack_names, titles)
  local net = { groups = {}, at = {}, into = {}, from = {}, names = rack_names }
  for _, l in ipairs(c.links) do add(net.into, l.owner, l); add(net.from, l.source, l) end
  local places, keys = {}, {}
  for key in pairs(c.nodes) do if not rack_names[key] then keys[#keys + 1] = key end end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local node, look, label, task = c.nodes[key], nil, nil, nil
    for _, k in ipairs(KNOWN) do
      if node.class:find(k[1], 1, true) then look, label, task = "machine", k[2], k[3]; break end
    end
    for _, s in ipairs(STACK) do if not look and node.class:find(s) then look = "tower" end end
    if not look then
      look, label, task = "machine", titles and titles[node.class] or nil, "other"
      local has = {}
      for _, p in ipairs(node.ports) do if p.group then has[p.group] = true end end
      for _, x in ipairs(BY_PORT) do if has[x[1]] then task = x[2]; break end end
    end
    local x, y = node.x, node.y
    local id = look == "tower" and string.format("%.0f %.0f %d", x / 10, y / 10, node.level or 1) or key
    local g = places[id]
    if not g then
      g = { nodes = {}, racks = {}, label = label, look = look, task = task, x = x, y = y, level = node.level or 1 }
      places[id] = g
      net.groups[#net.groups + 1] = g
    end
    g.nodes[#g.nodes + 1] = node
    net.at[key] = g
  end
  for _, g in ipairs(net.groups) do
    table.sort(g.nodes, function(a, b)
      if (a.group or 9) ~= (b.group or 9) then return (a.group or 9) < (b.group or 9) end
      return a.key < b.key
    end)
    local seen = {}
    for _, node in ipairs(g.nodes) do
      for _, l in ipairs(net.from[node.key] or {}) do
        if rack_names[l.owner] and not seen[l.owner] then seen[l.owner] = true; g.racks[#g.racks + 1] = l.owner end
      end
    end
    table.sort(g.racks, function(a, b)
      local x, y = sort_key(rack_names[a]), sort_key(rack_names[b])
      if x ~= y then return x < y end
      return a < b
    end)
  end
  -- Türme mit Racks bekommen eine eigene Farbe, Reihe für Reihe.
  local with = {}
  for _, g in ipairs(net.groups) do if g.look == "tower" and #g.racks > 0 then with[#with + 1] = g end end
  table.sort(with, function(a, b)
    local ra, rb = math.floor(a.y / 200), math.floor(b.y / 200)
    if ra ~= rb then return ra > rb end
    if a.x ~= b.x then return a.x > b.x end
    return a.y > b.y
  end)
  for i, g in ipairs(with) do g.color = i end
  return net
end

-- Der Turm, an dem ein Rack hängt, oder nil
function Net.tower_of(net, key)
  for _, l in ipairs(net.into[key] or {}) do
    local g = net.at[l.source]
    if g and g.color then return g end
  end
  return nil
end

-- Alle Leitungen von diesen Geräten zurück bis zum Anfang. down: auch die, die von ihnen abgehen.
function Net.trace(net, keys, down)
  local lit, seen, todo = {}, {}, {}
  for _, k in ipairs(keys) do
    todo[#todo + 1] = k
    if down then for _, l in ipairs(net.from[k] or {}) do lit[l] = true end end
  end
  while #todo > 0 do
    local key = table.remove(todo)
    if not seen[key] then
      seen[key] = true
      for _, l in ipairs(net.into[key] or {}) do lit[l] = true; todo[#todo + 1] = l.source end
    end
  end
  return lit
end

-- "C22 bis C33" statt "Turm mit C22 bis C33"
function Net.short(title)
  local start = L"Turm mit "
  return title:sub(1, #start) == start and title:sub(#start + 1) or title
end

function Net.title(net, g, device_name)
  if g.name then return g.name end
  if g.label then return g.label end
  if #g.racks > 0 then
    local first, last = net.names[g.racks[1]], net.names[g.racks[#g.racks]]
    return L"Turm mit " .. first .. (#g.racks > 1 and L" bis " .. last or "")
  end
  local parts, seen = {}, {}
  for _, node in ipairs(g.nodes) do
    local name = device_name(node) or L"Gerät"
    if not seen[name] then seen[name] = true; parts[#parts + 1] = name end
  end
  return table.concat(parts, " + ")
end

-- "Turm mit C22 bis C33, Buchse 3 (Strom, Netzwerk)": je Ziel und Buchse ein Stück. short: Kommt alles von derselben
-- Stelle, bleiben die Sorten weg.
function Net.sources(net, keys, kind_names, device_name, short)
  local list, by = {}, {}
  for _, key in ipairs(keys) do
    for _, l in ipairs(net.into[key] or {}) do
      local g = net.at[l.source]
      local title = g and Net.title(net, g, device_name) or net.names[l.source] or L"unbekannt"
      local id = title .. (l.outlet or "")
      if not by[id] then
        by[id] = { title = title, outlet = l.outlet, kinds = {}, seen = {} }
        list[#list + 1] = by[id]
      end
      if not by[id].seen[l.group] then by[id].seen[l.group] = true; table.insert(by[id].kinds, l.group) end
    end
  end
  local out = {}
  for i, x in ipairs(list) do
    table.sort(x.kinds)
    for k, v in ipairs(x.kinds) do x.kinds[k] = kind_names[v] end
    out[i] = x.title .. (x.outlet and L", Buchse " .. x.outlet or "") .. (short and #list == 1 and "" or " (" .. table.concat(x.kinds, ", ") .. ")")
  end
  return out
end

return Net
