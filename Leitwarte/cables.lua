-- Liest Leitungen, Buchsen und die Geräte daran aus dem Spiel. Liest nur und ändert nichts.
--
-- Im Spiel gemessen: Jede eingesteckte Leitung ist eine DCTCableRouteComponent an dem Gerät, in das sie hineingeht.
-- Ihre zwei Stecker stehen in Plugs. Für Strom, Netzwerk und Kühlung stehen am Gerät auch die Felder PowerSource
-- (woher), PowerOutlet (Buchse, ab 0) und PowerCablePoints (die Ecken in cm), bei Verteilern InputSource und so weiter.
-- Wo diese Angaben fehlen, sagen die Stecker, zu welchen zwei Buchsen die Leitung gehört.
local L = require("lang")
local Cables = {}

local POWER, DATA, WATER, DRAIN, COOLANT, HIGH, MEDIUM = 1, 2, 3, 4, 5, 6, 7
Cables.NAMES = { L"Strom", L"Netzwerk", L"Zuwasser", L"Abwasser", L"Kühlmittel", L"Hochspannung", L"Mittelspannung" }
local PREFIX_GROUP = { Power = POWER, Data = DATA, Cooling = COOLANT, Water = WATER, Drain = DRAIN }
-- Sorte einer Buchse (Feld Kind), in der Reihenfolge der Namen im Spiel: Power, Cooling, Data, Water, Drain,
-- MediumVoltage, HighVoltage. Wird beim Lesen an bekannten Buchsen nachgeprüft (learn_kinds).
local KIND_GROUP = { [0] = POWER, COOLANT, DATA, WATER, DRAIN, MEDIUM, HIGH }
local FIXED = { DCTWaterMain = WATER, DCTSewer = DRAIN, DCTNetworkHub = DATA }   -- feste Anschlüsse der Halle

local NEAR = 25              -- cm: so nah muss ein Stecker an seiner Buchse sein
local CELL = 50              -- cm: Suchfelder für die nächste Buchse
local FIT = 80               -- cm: so weit dürfen die Enden eines Weges zusammen neben den Steckern liegen
local INLET = "DCTCombinerInlet"

local function safe(fn)
  local ok, v = pcall(fn)
  if ok then return v end
  return nil
end

local function name_of(o) return safe(function() return o:GetFName():ToString() end) end
local function key_of(o) return safe(function() return o:GetFullName() end) end
local function class_of(o) return safe(function() return o:GetClass():GetFName():ToString() end) end

-- Ein Objekt aus einem Feld, oder nil. An einem leeren Feld darf man nichts aufrufen, sonst stürzt das Spiel ab.
local function object(o, field)
  local v = safe(function() return o[field] end)
  return DCT.valid(v) and v or nil
end

local function component_place(c)
  return safe(function() local l = c:K2_GetComponentLocation(); return { x = l.X + 0, y = l.Y + 0, z = l.Z + 0 } end)
end

local function actor_place(o)
  return safe(function() local l = o:K2_GetActorLocation(); return { x = l.X + 0, y = l.Y + 0, z = l.Z + 0 } end)
end

local function whole(v) return math.tointeger(tonumber(v)) end
local function kind_of(o) return o and whole(safe(function() return DCT.value(o.Kind) end)) end

local function far(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end
local function flat(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end

local function each(array, fn)
  safe(function()
    array:ForEach(function(_, e)
      local v = safe(function() return e:get() end)
      if v ~= nil then fn(v) end
    end)
  end)
end

-- Felder einer Klasse oder Struktur: Name -> Art. Listen von Punkten heißen "Points", Listen von Strukturen { struct }.
local function own_fields(type, out)
  pcall(function()
    type:ForEachProperty(function(p)
      local kind = safe(function() return p:GetClass():GetFName():ToString() end) or "?"
      if kind == "ArrayProperty" then
        local struct = safe(function()              -- GetStruct nur fragen, wenn wirklich Strukturen in der Liste sind
          local inner = p:GetInner()
          return inner:GetClass():GetFName():ToString() == "StructProperty" and inner:GetStruct() or nil
        end)
        local inner = DCT.valid(struct) and name_of(struct)
        if inner then kind = inner:find("^Vector") and "Points" or { struct = struct } end
      end
      out[name_of(p) or "?"] = kind
    end)
  end)
  return out
end

local STOP = { Actor = true, ActorComponent = true, SceneComponent = true, Object = true, Pawn = true }
local field_cache = {}
local function fields_of(o)
  local class = safe(function() return o:GetClass() end)
  local id = DCT.valid(class) and key_of(class)
  if not id then return {} end
  if field_cache[id] then return field_cache[id] end
  local out, cur = {}, class
  for _ = 1, 14 do
    if not DCT.valid(cur) or STOP[name_of(cur) or "Object"] then break end
    own_fields(cur, out)
    cur = safe(function() return cur:GetSuperStruct() end)
  end
  field_cache[id] = out
  return out
end

local struct_cache = {}
local function struct_fields(struct)
  local id = key_of(struct) or name_of(struct) or "?"
  if not struct_cache[id] then struct_cache[id] = own_fields(struct, {}) end
  return struct_cache[id]
end

local function read_points(array)
  local out = {}
  each(array, function(p)
    local v = safe(function() return { x = p.X + 0, y = p.Y + 0, z = p.Z + 0 } end)
    if v then out[#out + 1] = v end
  end)
  return out
end

-- Die Bauteile des Spiels an einem Gerät, ohne Buchsen und Leitungen selbst
local function parts_of(owner)
  local out, class = {}, DCT.object("/Script/Engine.ActorComponent")
  local list = DCT.valid(class) and safe(function() return owner:K2_GetComponentsByClass(class) end)
  for i = 1, list and safe(function() return #list end) or 0 do
    local c = list[i]
    if type(c) == "userdata" or type(c) == "table" then c = safe(function() return c.get and c:get() end) or c end
    local name = DCT.valid(c) and class_of(c) or ""
    if name:find("DCT", 1, true) and name ~= "DCTCableRouteComponent" and name ~= "DCTCablePortComponent" then out[#out + 1] = c end
  end
  return out
end

-- Alle Wege, die an einem Gerät gespeichert sind und nicht schon zu Strom, Netzwerk, Kühlung oder Input gehören:
-- { points, kind }. kind ist nil, wenn die Sorte nicht dabeisteht.
local TAKEN = { PowerCablePoints = true, DataCablePoints = true, CoolingCablePoints = true, InputCablePoints = true }
local function other_paths(owner)
  local out = {}
  -- Ohne Ecken läuft die Leitung direkt. Das zählt nur, wenn auch die Sorte dabeisteht.
  local function add(points, kind) if #points > 0 or kind then out[#out + 1] = { points = points, kind = kind } end end
  local function look(o)
    for name, kind in pairs(fields_of(o)) do
      if kind == "Points" and not TAKEN[name] then
        local prefix = name:match("^(%a-)Cable")
        add(read_points(safe(function() return o[name] end)), prefix and PREFIX_GROUP[prefix])
      elseif type(kind) == "table" then
        local inside, lists = struct_fields(kind.struct), {}
        for field, k in pairs(inside) do if k == "Points" then lists[#lists + 1] = field end end
        if #lists > 0 then
          each(safe(function() return o[name] end), function(s)
            local group = inside.Kind and KIND_GROUP[kind_of(s) or -1]
            for _, field in ipairs(lists) do add(read_points(safe(function() return s[field] end)), group) end
          end)
        end
      end
    end
  end
  look(owner)
  for _, c in ipairs(parts_of(owner)) do look(c) end
  return out
end

-- Buchsen ------------------------------------------------------------------------------------------

local function cell(x, y) return math.floor(x / CELL) .. " " .. math.floor(y / CELL) end

local function read_ports(out)
  out.cells = {}
  for _, port in ipairs(DCT.find_all("DCTCablePortComponent")) do
    local owner = safe(function() return port:GetOwner() end)
    local key = DCT.valid(owner) and key_of(owner)
    local p = key and component_place(port)
    if p then
      local node = out.nodes[key]
      if not node then
        node = { key = key, actor = owner, class = class_of(owner) or "?", ports = {} }
        out.nodes[key] = node
      end
      p.key, p.kind = key, kind_of(port)
      node.ports[#node.ports + 1] = p
      local id = cell(p.x, p.y)
      out.cells[id] = out.cells[id] or {}
      table.insert(out.cells[id], p)
      out.ports = out.ports + 1
    end
  end
end

-- Die nächste Buchse zu einem Stecker. mine: an diesem Gerät, sonst an jedem anderen. like: nur Buchsen dieser Sorte.
local function nearest(out, plug, key, mine, like)
  local best, away = nil, NEAR
  local cx, cy = math.floor(plug.x / CELL), math.floor(plug.y / CELL)
  for i = cx - 1, cx + 1 do
    for j = cy - 1, cy + 1 do
      for _, p in ipairs(out.cells[i .. " " .. j] or {}) do
        if (p.key == key) == mine and (not like or like == KIND_GROUP[p.kind or -1]) then
          local d = far(p, plug)
          if d < away then best, away = p, d end
        end
      end
    end
  end
  return best, away
end

-- Prüft die Reihenfolge der Sorten an Buchsen, deren Sorte sicher ist.
local function learn_kinds(out, racks)
  local text, seen = {}, {}
  local function learn(kind, group, from)
    if not kind or seen[from] then return end
    seen[from] = true
    if KIND_GROUP[kind] ~= group then
      DCT.warn(L"Sorte %d war als %s angenommen, ist aber %s", kind, Cables.NAMES[KIND_GROUP[kind] or 0] or "?", Cables.NAMES[group])
      KIND_GROUP[kind] = group
    end
    text[#text + 1] = from .. "=" .. kind
  end
  for _, rack in ipairs(racks) do
    for _, prefix in ipairs({ "Power", "Data", "Cooling" }) do
      if not seen[prefix] then learn(kind_of(object(rack, prefix .. "Port")), PREFIX_GROUP[prefix], prefix) end
    end
    if seen.Power and seen.Data and seen.Cooling then break end
  end
  for _, node in pairs(out.nodes) do
    if FIXED[node.class] then learn(node.ports[1].kind, FIXED[node.class], node.class) end
    -- Ein Trafo nimmt nur Mittelspannung, ein Reaktor liefert nur Hochspannung.
    if node.class:find("MegaTransformer", 1, true) then learn(kind_of(object(node.actor, "InputPort")), MEDIUM, L"Trafo") end
    if node.class:find("MegaReactor", 1, true) and node.ports[1] then learn(node.ports[1].kind, HIGH, L"Reaktor") end
  end
  table.sort(text)
  out.kinds = table.concat(text, ", ")
end

-- Die Nummer der Buchse an einem Verteiler (ab 1) und wie viele er hat
local function outlets_of(node)
  if not node.outlets then
    node.outlets = {}
    if fields_of(node.actor).OutletPorts then
      each(safe(function() return node.actor.OutletPorts end), function(port)
        node.outlets[#node.outlets + 1] = DCT.valid(port) and component_place(port) or false
      end)
    end
  end
  return node.outlets
end

local function outlet_at(node, port)
  for i, p in ipairs(outlets_of(node)) do if p and far(p, port) < 1 then return i end end
  return nil
end

-- Leitungen ----------------------------------------------------------------------------------------

local function add_node(out, actor, key)
  if out.nodes[key] then return end
  out.nodes[key] = { key = key, actor = actor, class = class_of(actor) or "?", ports = {} }
end

-- Gespeichert sind nur die Ecken. Von der letzten Ecke geht es gerade zum Stecker, also zählt nur, wie weit sie
-- seitlich daneben liegt, und ein wenig der Abstand, damit bei Gleichstand die nähere gewinnt.
local function beside(p, plug) return math.min(math.abs(p.x - plug.x), math.abs(p.y - plug.y)) + 0.02 * flat(p, plug) end

-- Dreht den Weg so, dass er bei a beginnt, und gibt zurück, wie schlecht seine Enden zu a und b passen.
local function fit(points, a, b)
  local first, last = points[1], points[#points]
  local straight, turned = beside(first, a) + beside(last, b), beside(last, a) + beside(first, b)
  if turned >= straight then return points, straight end
  local back = {}
  for i = #points, 1, -1 do back[#back + 1] = points[i] end
  return back, turned
end

-- Alles auf einmal:
-- links: { group, owner, source, outlet, points, z, guess }  guess: der Weg ist unbekannt, nur die Enden stimmen
-- nodes: Schlüssel -> { key, actor, class, ports, group }    alle Geräte mit Buchsen oder Leitungen
function Cables.read(racks)
  local out = { links = {}, nodes = {}, ports = 0, routes = 0, empty = 0, lost = 0, helpers = 0, guessed = 0, matched = 0, same = 0, checked = 0, unknown = {} }
  read_ports(out)
  learn_kinds(out, racks)
  local paths = {}
  local function odd(owner, name)
    local what = (class_of(owner) or "?") .. "." .. name
    out.unknown[what] = (out.unknown[what] or 0) + 1
  end
  for _, route in ipairs(DCT.find_all("DCTCableRouteComponent")) do
    out.routes = out.routes + 1
    if out.routes == 1 then                          -- die Farben, die das Spiel selbst für diese Leitungen nimmt
      local function color(field) return safe(function() local c = route[field]; return { R = c.R + 0, G = c.G + 0, B = c.B + 0, A = 1 } end) end
      out.high, out.medium = color("HvColor"), color("MvColor")
    end
    local ends = {}
    each(safe(function() return route.Plugs end), function(plug)
      if #ends < 2 and DCT.valid(plug) then ends[#ends + 1] = component_place(plug) end
    end)
    local owner = safe(function() return route:GetOwner() end)
    if #ends < 2 or not DCT.valid(owner) then
      out.empty = out.empty + 1                      -- nichts eingesteckt
    else
      local key, name = key_of(owner), name_of(route) or "?"
      -- Ende b steckt an diesem Gerät, Ende a an dem, von dem die Leitung kommt.
      local a, b = ends[1], ends[2]
      local b1, db1 = nearest(out, b, key, true)
      local a1, da1 = nearest(out, a, key, false, b1 and KIND_GROUP[b1.kind or -1])
      local b2, db2 = nearest(out, a, key, true)
      local a2, da2 = nearest(out, b, key, false, b2 and KIND_GROUP[b2.kind or -1])
      if da2 + db2 < da1 + db1 then a, b, a1, b1 = b, a, a2, b2 end

      local prefix = name:match("^(%a-)Route")
      -- Nur die Leitung, auf die das Feld PowerRoute zeigt, gehört zu PowerSource. Weitere können ähnlich heißen.
      local main = prefix and prefix ~= "" and fields_of(owner)[prefix .. "Source"] == "ObjectProperty" and object(owner, prefix .. "Route")
      local known = main and key_of(main) == key_of(route)
      local source = known and object(owner, prefix .. "Source")
      local from, outlet, points = source and key_of(source), nil, nil
      if from then
        outlet = whole(safe(function() return owner[prefix .. "Outlet"] end))
        outlet = outlet and outlet >= 0 and outlet + 1 or nil
        points = fields_of(owner)[prefix .. "CablePoints"] == "Points" and read_points(owner[prefix .. "CablePoints"]) or nil
        if a1 then                                   -- Selbstprüfung: Sagen die Stecker dasselbe wie die Felder?
          out.checked = out.checked + 1
          if a1.key == from then out.same = out.same + 1 end
        end
        add_node(out, source, from)
      elseif a1 then
        from, outlet = a1.key, outlet_at(out.nodes[a1.key], a1)
        out.matched = out.matched + 1
      end
      local port = known and object(owner, prefix .. "Port")
      local kind = port and kind_of(port) or b1 and b1.kind or a1 and a1.kind
      local group = PREFIX_GROUP[prefix] or KIND_GROUP[kind or -1]
      if not known and not (out.nodes[key] and #out.nodes[key].ports > 0) then
        -- Ein Gerät ohne eine einzige Buchse: ein Hilfsobjekt, mit dem das Spiel beim Verlegen eine Vorschau zeigt.
        out.helpers = out.helpers + 1
      elseif not (from and group and key) then
        out.lost = out.lost + 1
        odd(owner, name)
      else
        add_node(out, owner, key)
        local link = { group = group, owner = key, source = from, outlet = outlet, z = b.z, a = a, b = b, points = points }
        if points and #points > 0 then link.points = fit(points, a, b)
        elseif not points then
          paths[key] = paths[key] or other_paths(owner)
          local best, away, where = nil, FIT, nil
          for i, p in ipairs(paths[key]) do
            if not p.used and (p.kind == nil or p.kind == group) then
              local line, d = p.points, FIT - 1
              if #line > 0 then line, d = fit(line, a, b) end
              if d < away then best, away, where = line, d, i end
            end
          end
          if best then
            link.points, paths[key][where].used = best, true
          else
            link.points, link.guess = {}, true
            out.guessed = out.guessed + 1
            odd(owner, name)
          end
        end
        out.links[#out.links + 1] = link
      end
    end
  end

  -- Die Eingänge eines Kombinierers sind im Spiel eigene Objekte. Auf der Karte gehören sie zum Kombinierer.
  local alias = {}
  for key, node in pairs(out.nodes) do
    if node.class == INLET then
      local place = actor_place(node.actor)
      local main = fields_of(node.actor).Combiner == "ObjectProperty" and object(node.actor, "Combiner")
      local to = main and key_of(main)
      if not to and place then
        local away = 150
        for other, n in pairs(out.nodes) do
          local p = n.class ~= INLET and n.class:find("Combiner", 1, true) and actor_place(n.actor)
          if p and far(p, place) < away then to, away = other, far(p, place) end
        end
      end
      if to then
        if main then add_node(out, main, to) end
        alias[key] = to
      end
    end
  end
  for key, to in pairs(alias) do
    for _, p in ipairs(out.nodes[key].ports) do table.insert(out.nodes[to].ports, p) end
    out.nodes[key] = nil
  end
  for _, l in ipairs(out.links) do l.owner, l.source = alias[l.owner] or l.owner, alias[l.source] or l.source end

  -- Die Sorte eines Geräts ist die, die an seinen Buchsen am häufigsten vorkommt.
  for _, node in pairs(out.nodes) do
    local number, most = {}, 0
    node.group = FIXED[node.class]
    for _, p in ipairs(node.ports) do
      local g = KIND_GROUP[p.kind or -1]
      p.group = g
      if g then
        number[g] = (number[g] or 0) + 1
        if number[g] > most and not FIXED[node.class] then node.group, most = g, number[g] end
      end
    end
  end
  return out
end

function Cables.outlet_count(node) return #outlets_of(node) end

-- Der Name, den das Spiel dem Gerät gibt, z. B. "Stromverteiler 12", oder nil
function Cables.device_name(node)
  if node.name == nil then
    local text = fields_of(node.actor).DeviceName and safe(function() return DCT.value(node.actor.DeviceName) end)
    node.name = type(text) == "string" and text:find("%S") and text or false
  end
  return node.name or nil
end

-- Der Weg einer Leitung als Linie. from und to sind die Flächen der beiden Geräte: { x, y, hx, hy }, Mitte und halbe
-- Seiten. Die Enden laufen bis zur Mitte weiter und verschwinden unter dem Gerät. Sonst bleibt ein Spalt, weil jede
-- Sorte in ihrer Spur etwas verschoben gezeichnet wird.
local EDGE = 3               -- cm: so weit innen muss eine Leitung unter das Gerät laufen
function Cables.line(link, from, to)
  local a, b, middle = link.a, link.b, {}
  for i, p in ipairs(link.points) do middle[i] = p end
  local function upright(plug, box)                  -- sitzt der Stecker oben oder unten am Gerät statt an der Seite?
    return box.hy - math.abs(plug.y - box.y) <= box.hx - math.abs(plug.x - box.x)
  end
  if #middle == 0 then middle[1] = to and upright(b, to) and { x = b.x, y = a.y } or { x = a.x, y = b.y } end
  -- Vom letzten Punkt p vor dem Gerät gerade hinein, wenn er davor liegt, sonst um eine Ecke zu der Seite mit dem Stecker
  local function finish(p, plug, box)
    if not box then return { plug } end
    local inside_x, inside_y = math.abs(p.x - box.x) <= box.hx - EDGE, math.abs(p.y - box.y) <= box.hy - EDGE
    if inside_x then return { { x = p.x, y = box.y } } end
    if inside_y then return { { x = box.x, y = p.y } } end
    local function into(v, mid, half) return math.max(mid - half + EDGE, math.min(mid + half - EDGE, v)) end
    if upright(plug, box) then
      local x = into(plug.x, box.x, box.hx)
      return { { x = x, y = p.y }, { x = x, y = box.y } }
    end
    local y = into(plug.y, box.y, box.hy)
    return { { x = p.x, y = y }, { x = box.x, y = y } }
  end
  local list = {}
  local first, last = finish(middle[1], a, from), finish(middle[#middle], b, to)
  for i = #first, 1, -1 do list[#list + 1] = first[i] end
  for _, p in ipairs(middle) do list[#list + 1] = p end
  for _, p in ipairs(last) do list[#list + 1] = p end
  return list
end

-- Fasst Strecken zusammen, die auf derselben Linie liegen. lines: { { x, y }, ... } je Leitung. Gibt { x1, y1, x2, y2 }.
local SAME = 5               -- cm: so nah beieinander gilt es als dieselbe Linie
function Cables.merge(lines)
  local rows, order, out, slanted = {}, {}, {}, {}
  local function add(dir, at, from, to)
    local id = dir .. math.floor(at / SAME + 0.5)
    if not rows[id] then rows[id] = { dir = dir, at = at }; order[#order + 1] = id end
    table.insert(rows[id], { math.min(from, to), math.max(from, to) })
  end
  for _, line in ipairs(lines) do
    for i = 2, #line do
      local x1, y1, x2, y2 = line[i - 1][1], line[i - 1][2], line[i][1], line[i][2]
      local dx, dy = math.abs(x2 - x1), math.abs(y2 - y1)
      if dx < 1 and dy < 1 then                      -- geht nur nach oben oder unten
      elseif dy < SAME / 2 then add("h", y1, x1, x2)
      elseif dx < SAME / 2 then add("v", x1, y1, y2)
      else
        local id = string.format("%.0f %.0f %.0f %.0f", x1, y1, x2, y2)
        if not slanted[id] then slanted[id] = true; out[#out + 1] = { x1, y1, x2, y2 } end
      end
    end
  end
  for _, id in ipairs(order) do
    local row = rows[id]
    table.sort(row, function(a, b) return a[1] < b[1] end)
    local from, to = row[1][1], row[1][2]
    local function done()
      out[#out + 1] = row.dir == "h" and { from, row.at, to, row.at } or { row.at, from, row.at, to }
    end
    for i = 2, #row do
      if row[i][1] <= to + 1 then to = math.max(to, row[i][2])
      else done(); from, to = row[i][1], row[i][2] end
    end
    done()
  end
  return out
end

return Cables
