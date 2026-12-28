-- Rechnet für die drei Werkzeuge der Karte: Fehlersuche, Ausfall-Vorschau und Suche. Liest nur, was schon da ist.
local L = require("lang")
local Tools = {}

Tools.BAD, Tools.SLOW, Tools.HINT = 1, 2, 3        -- läuft nicht, läuft langsamer, nur ein Hinweis

-- Zustände, wie sie das ModKit meldet
local STATE = {
  no_power = { Tools.BAD, L"kein Strom" }, no_network = { Tools.BAD, L"kein Netzwerk" }, network_outage = { Tools.BAD, L"Netzwerkausfall" },
  missing_parts = { Tools.BAD, L"Teile fehlen" }, psu_overloaded = { Tools.BAD, L"Netzteil überlastet" },
  throttled = { Tools.SLOW, L"gedrosselt" }, off = { Tools.HINT, L"ausgeschaltet" },
}
-- Die Abteilungen aller Listen: { Rang, Name, Sorte für die Farbe }. Fehler stehen immer ganz oben.
local ERRORS, RACKS, PLACES = { 0, L"Fehler" }, { 6, "Racks" }, { 7, L"Arbeitsplätze und mehr" }
local POWER, COOLING, WATER, NETWORK, DRAIN = { 1, L"Strom", 1 }, { 2, L"Kühlung", 5 }, { 3, L"Wasser", 3 }, { 4, L"Netzwerk", 2 }, { 5, L"Abwasser", 4 }
Tools.ERRORS, Tools.RACKS = ERRORS, RACKS
local BY_TASK = { high = POWER, medium = POWER, power = POWER, cooling = COOLING, water = WATER, data = NETWORK, drain = DRAIN }
local BY_KIND = { POWER, NETWORK, WATER, DRAIN, COOLING, POWER, POWER }

-- Wohin gehört diese Gruppe? Ein Turm mit Racks zu den Racks, ein anderer Turm nach seinem ersten Verteiler.
function Tools.section(g)
  if g.look ~= "tower" then return BY_TASK[g.task] or PLACES end
  if #g.racks > 0 and not g.parent then return RACKS end
  return BY_KIND[g.nodes[1].group or 0] or PLACES
end
local NEEDED = { L"Strom", L"Netzwerk" }             -- ohne diese Leitungen läuft kein Rack

local function small(text)                           -- kleine Buchstaben, auch bei Umlauten
  return (text:lower():gsub("Ä", "ä"):gsub("Ö", "ö"):gsub("Ü", "ü"))
end

-- Woran hängt das Rack mit dieser Sorte? Zum Beispiel "Turm mit C22 bis C33, Buchse 3"
local function fed_by(net, key, group, title)
  for _, l in ipairs(net.into[key] or {}) do
    if l.group == group then
      local g = net.at[l.source]
      return (g and title(g) or L"unbekannt") .. (l.outlet and L", Buchse " .. l.outlet or "")
    end
  end
  return nil
end

-- racks: { key, name, status, state, kind }. names: Namen der Sorten. title(g): Name einer Gruppe.
-- count(node): wie viele Buchsen ein Verteiler hat.
-- Gibt { level, title, detail, key oder group } zurück, das Schlimmste zuerst.
function Tools.problems(racks, net, names, title, count)
  local out, wired, number = {}, {}, {}
  for _, r in ipairs(racks) do
    wired[r.key], number[r.kind] = {}, (number[r.kind] or 0) + 1
    for _, l in ipairs(net.into[r.key] or {}) do wired[r.key][l.group] = true end
  end
  -- Wie viele Racks derselben Art haben welche Leitung?
  local usual = {}
  for _, r in ipairs(racks) do
    usual[r.kind] = usual[r.kind] or {}
    for g in pairs(wired[r.key]) do usual[r.kind][g] = (usual[r.kind][g] or 0) + 1 end
  end
  for _, r in ipairs(racks) do
    local s = STATE[r.status]
    if not s and r.status ~= "running" then s = { Tools.HINT, r.state } end
    local missing = {}
    for g = 1, #NEEDED do if not wired[r.key][g] then missing[#missing + 1] = NEEDED[g] end end
    if s then
      local detail = r.status == "no_power" and fed_by(net, r.key, 1, title) or (r.status == "no_network" or r.status == "network_outage") and fed_by(net, r.key, 2, title)
      if #missing > 0 then detail = L"keine Leitung eingesteckt: " .. table.concat(missing, ", ") end
      out[#out + 1] = { level = s[1], title = r.name .. ": " .. s[2], detail = detail or r.model, key = r.key }
    elseif #missing > 0 then
      out[#out + 1] = { level = Tools.BAD, title = r.name .. L": Leitung fehlt", detail = L"keine Leitung für " .. table.concat(missing, ", "), key = r.key }
    end
    local less = {}
    for g = #NEEDED + 1, 5 do
      if not wired[r.key][g] and (usual[r.kind][g] or 0) * 2 > number[r.kind] then less[#less + 1] = names[g] end
    end
    if #less > 0 then
      out[#out + 1] = { level = Tools.HINT, title = r.name .. L": ohne " .. table.concat(less, ", "), detail = L"die meisten dieser Art haben es", key = r.key }
    end
  end
  for _, g in ipairs(net.groups) do
    if g.look == "tower" then
      local full, all, alone = 0, 0, {}
      for _, node in ipairs(g.nodes) do
        local n, used, seen = count(node), 0, {}
        for _, l in ipairs(net.from[node.key] or {}) do
          local id = l.outlet or l
          if not seen[id] then seen[id] = true; used = used + 1 end
        end
        if n > 0 then all = all + 1; if used >= n then full = full + 1 end end
        if used > 0 and not net.into[node.key] then alone[#alone + 1] = names[node.group] or L"Verteiler" end
      end
      if #alone > 0 then
        out[#out + 1] = { level = Tools.BAD, title = L"Kein Zulauf: " .. title(g), detail = L"nichts kommt an für " .. table.concat(alone, ", "), group = g }
      end
      if full > 0 then
        out[#out + 1] = { level = Tools.HINT, title = L"Voll: " .. title(g), detail = full == all and L"keine Buchse mehr frei" or full .. L" von " .. all .. L" Verteilern sind voll", group = g }
      end
    end
  end
  for i, p in ipairs(out) do p.order = i end
  table.sort(out, function(a, b)
    if a.level ~= b.level then return a.level < b.level end
    return a.order < b.order
  end)
  return out
end

-- Was fällt aus, wenn diese Geräte ausfallen? Ein Gerät ist betroffen, wenn von einer Sorte alles ausbleibt. Kommt
-- noch etwas an, zum Beispiel von einem anderen Trafo, bekommt es nur weniger.
-- Gibt zurück: lost: Schlüssel -> { Sorte -> true }, was dort fehlt. less: Schlüssel -> true. lines: die toten Leitungen.
function Tools.outage(net, keys)
  local dead, lost, less, lines = {}, {}, {}, {}
  for _, k in ipairs(keys) do dead[k] = true end
  local again = true
  while again do
    again = false
    for owner, links in pairs(net.into) do
      local all, gone, weak = {}, {}, false
      for _, l in ipairs(links) do
        all[l.group] = (all[l.group] or 0) + 1
        if dead[l.source] then gone[l.group] = (gone[l.group] or 0) + 1; weak = true
        elseif less[l.source] then weak = true end
      end
      for g, n in pairs(gone) do
        if n == all[g] and not (lost[owner] and lost[owner][g]) then
          lost[owner] = lost[owner] or {}
          lost[owner][g], dead[owner], less[owner], again = true, true, nil, true
        end
      end
      if weak and not dead[owner] and not less[owner] then less[owner], again = true, true end
    end
  end
  for _, links in pairs(net.into) do for _, l in ipairs(links) do if dead[l.source] then lines[#lines + 1] = l end end end
  return lost, less, lines
end

-- Fasst einen Ausfall zusammen, nach Sorten getrennt. racks[Sorte] und others[Sorte] sagen, wem was fehlt.
function Tools.summary(net, g)
  local keys, own = {}, {}
  for i, node in ipairs(g.nodes) do keys[i] = node.key; own[node.key] = true end
  local lost, less, lines = Tools.outage(net, keys)
  for k in pairs(own) do lost[k] = nil end
  local s = { lost = lost, less = less, lines = lines, racks = {}, others = {}, groups = {}, all = 0, hit = 0, weak = 0, devices = 0 }
  for key in pairs(net.names) do
    s.all = s.all + 1
    if lost[key] then
      s.hit = s.hit + 1
      for kind in pairs(lost[key]) do s.racks[kind] = s.racks[kind] or {}; table.insert(s.racks[kind], key) end
    elseif less[key] then s.weak = s.weak + 1 end
  end
  for _, x in ipairs(net.groups) do
    if x ~= g and x ~= g.parent then
      local missing = nil
      for _, node in ipairs(x.nodes) do
        for kind in pairs(lost[node.key] or {}) do missing = missing or {}; missing[kind] = true end
      end
      if missing then
        s.groups[#s.groups + 1] = { group = x, lost = missing }
        s.devices = s.devices + 1
        for kind in pairs(missing) do s.others[kind] = s.others[kind] or {}; table.insert(s.others[kind], x) end
      end
    end
  end
  return s
end

-- Welche Sorte zählt am meisten, wenn mehrere fehlen? Hochspannung, Mittelspannung, Strom, Netzwerk, Zuwasser, ...
Tools.ORDER = { 6, 7, 1, 2, 3, 5, 4 }
function Tools.worst(missing)
  for _, g in ipairs(Tools.ORDER) do if missing[g] then return g end end
  return nil
end

-- Alles, was etwas versorgt oder versorgen kann, einzeln nach Abteilung. In einem Turm stecken mehrere Verteiler, sie
-- zählen jeder für sich: { group, title, place, summary }. Die wichtigsten zuerst.
function Tools.weakest(net)
  local out = {}
  for _, u in ipairs(net.units) do
    local s = Tools.summary(net, u)
    out[#out + 1] = { group = u, title = u.name, place = Tools.section(u), summary = s, off = math.max(#(s.racks[1] or {}), #(s.racks[2] or {})) }
  end
  table.sort(out, function(a, b)
    if a.off ~= b.off then return a.off > b.off end
    if a.summary.hit ~= b.summary.hit then return a.summary.hit > b.summary.hit end
    if a.summary.weak ~= b.summary.weak then return a.summary.weak > b.summary.weak end
    if a.summary.devices ~= b.summary.devices then return a.summary.devices > b.summary.devices end
    if a.title ~= b.title then return a.title < b.title end
    return a.group.nodes[1].key < b.group.nodes[1].key
  end)
  return out
end

-- Stellt die Einträge zusammen: Maschinen, ganze Türme mit Racks und jeden Verteiler einzeln.
-- node_name(node): wie das Spiel das Gerät nennt.
function Tools.units(net, node_name)
  net.units = {}
  local by = {}
  for _, g in ipairs(net.groups) do
    if g.look ~= "tower" then
      if BY_TASK[g.task] then net.units[#net.units + 1] = g end
    else
      if #g.racks > 0 then net.units[#net.units + 1] = g end
      for _, node in ipairs(g.nodes) do
        local base = node_name(node) or L"Verteiler"
        local u = { nodes = { node }, racks = {}, look = "tower", parent = g, x = g.x, y = g.y, level = g.level, base = base, name = base }
        if #g.racks > 0 then
          u.name = base .. ": " .. require("net").short(g.name)
        else
          by[base] = by[base] or {}
          table.insert(by[base], u)
        end
        net.units[#net.units + 1] = u
      end
    end
  end
  for base, list in pairs(by) do
    Tools.top_down(list)
    for i, u in ipairs(list) do
      if #list > 1 then u.name = base .. L" Nr. " .. i end
      if #u.parent.nodes == 1 then u.parent.name = u.name end   -- überall derselbe Name
    end
  end
end

-- Sortiert von oben nach unten und von links nach rechts.
function Tools.top_down(list)
  table.sort(list, function(a, b)
    if math.abs(a.y - b.y) > 20 then return a.y > b.y end
    if a.x ~= b.x then return a.x > b.x end
    return a.nodes[1].key < b.nodes[1].key
  end)
end

-- Gleiche Namen bekommen Nummern, von oben nach unten und von links nach rechts: "Strom-Kombinierer Nr. 1"
function Tools.number(net, title)
  local by = {}
  for _, g in ipairs(net.groups) do
    g.base = title(g)
    by[g.base] = by[g.base] or {}
    table.insert(by[g.base], g)
  end
  for name, list in pairs(by) do
    Tools.top_down(list)
    for i, g in ipairs(list) do g.name, g.same = #list > 1 and name .. L" Nr. " .. i or name, #list end
  end
end

-- Suche: { title, detail, key } für Racks und { title, detail, groups } für alles andere, das Beste zuerst.
-- Mehr als fünf gleiche Geräte werden zu einem Treffer. other(g): weitere Namen einer Gruppe, z. B. wie das Spiel sie nennt.
function Tools.find(text, racks, net, title, other)
  local want = small(text):gsub("^%s+", ""):gsub("%s+$", "")
  local out, by_title, best = {}, {}, nil
  if want == "" then return out end
  local function rank(name)                          -- 1 genau, 2 fängt so an, 3 kommt darin vor
    name = small(name)
    if name == want then return 1 end
    local at = name:find(want, 1, true)
    return at == 1 and 2 or at and 3 or nil
  end
  for _, r in ipairs(racks) do
    local n = rank(r.name)
    if n then
      out[#out + 1] = { rank = n, title = r.name, detail = r.model .. ", " .. r.work .. ", " .. r.state, key = r.key }
      if n == 1 and not best then best = r.key end
    end
  end
  for _, g in ipairs(net.groups) do
    local name = (g.same or 1) > 5 and g.base or title(g)
    local n = rank(name)
    for _, o in ipairs(other(g)) do n = n or rank(o) and 3 end
    local holds = false
    for _, key in ipairs(g.racks) do holds = holds or key == best end
    if n or (holds and g.look == "tower") then
      local x = by_title[name]
      if not x then
        x = { rank = holds and 1.5 or n + 0.5, title = name, detail = holds and L"hier hängt " .. net.names[best] or nil, groups = {} }
        by_title[name] = x
        out[#out + 1] = x
      end
      x.groups[#x.groups + 1] = g
    end
  end
  for i, x in ipairs(out) do
    x.order = i
    if x.groups and not x.detail then
      x.detail = #x.groups == 1 and (other(x.groups[1])[1] or L"Gerät") or #x.groups .. L" Stück, jeder Klick zeigt das nächste"
    end
  end
  table.sort(out, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    return a.order < b.order
  end)
  return out
end

return Tools
