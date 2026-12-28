-- Schreibt einmal ins Log, wie das Spiel Kabel und Anschlüsse speichert. Liest nur und ändert nichts.
-- Wird nicht mehr gebraucht, sobald die Karte die Kabel zeichnet.
local MAX_POINTS, MAX_LINE = 40, 900
local BASE = { Object = true, Actor = true, ActorComponent = true, SceneComponent = true, PrimitiveComponent = true, Pawn = true, StaticMeshComponent = true }
local PLAIN = { BoolProperty = true, IntProperty = true, FloatProperty = true, DoubleProperty = true, ByteProperty = true, EnumProperty = true, NameProperty = true, StrProperty = true, TextProperty = true }
local WANTED = { "Cable", "Route", "Port", "Outlet", "Source", "Input", "Plug", "DeviceName" }

local function log(fmt, ...) DCT.log("Kabel: " .. fmt, ...) end

local function safe(fn)
  local ok, v = pcall(fn)
  if ok then return v end
end

local function name_of(o) return safe(function() return o:GetFName():ToString() end) or "?" end

local function class_of(o) return safe(function() return name_of(o:GetClass()) end) or "?" end

local function place(l) return string.format("%.0f,%.0f,%.0f", l.X, l.Y, l.Z) end

local function log_list(title, parts)
  local line = title
  for _, p in ipairs(parts) do
    if #line + #p > MAX_LINE then log("%s", line); line = title .. " (weiter)" end
    line = line .. " | " .. p
  end
  log("%s", line)
end

-- Alle Felder einer Klasse und ihrer Eltern bis zu den Klassen der Engine: { name, kind, inner }
local function fields(class)
  local out, cur = {}, class
  for _ = 1, 12 do
    if not DCT.valid(cur) or BASE[name_of(cur)] then break end
    pcall(function()
      cur:ForEachProperty(function(p)
        local f = { name = name_of(p), kind = safe(function() return name_of(p:GetClass()) end) or "?" }
        if f.kind == "StructProperty" then f.inner = safe(function() return name_of(p:GetStruct()) end) end
        if f.kind == "ArrayProperty" then
          f.inner = safe(function()
            local i = p:GetInner()
            local k = name_of(i:GetClass())
            return k == "StructProperty" and name_of(i:GetStruct()) or k
          end)
        end
        out[#out + 1] = f
      end)
    end)
    cur = safe(function() return cur:GetSuperStruct() end)
  end
  return out
end

local function is_point(inner) return inner == "Vector" or (inner or ""):find("^Vector_NetQuantize") ~= nil end

-- Liest nur Arten von Feldern, deren Aufbau bekannt ist.
local function read(o, f)
  if PLAIN[f.kind] then return safe(function() return tostring(DCT.value(o[f.name])) end) or "?" end
  if f.kind == "ObjectProperty" then
    local v = safe(function() return o[f.name] end)
    return DCT.valid(v) and class_of(v) .. ":" .. name_of(v) or "leer"
  end
  if f.kind == "StructProperty" and is_point(f.inner) then return safe(function() return place(o[f.name]) end) or "?" end
  if f.kind == "ArrayProperty" then
    local out, n = {}, 0
    pcall(function()
      o[f.name]:ForEach(function(_, e)
        n = n + 1
        if n > MAX_POINTS then return end
        if is_point(f.inner) then out[#out + 1] = safe(function() return place(e:get()) end) or "?"
        elseif f.inner == "ObjectProperty" and n <= 4 then
          local v = safe(function() return e:get() end)
          out[#out + 1] = DCT.valid(v) and class_of(v) or "leer"
        end
      end)
    end)
    return n .. " [" .. table.concat(out, " ") .. "]"
  end
  return "-"
end

local function wanted(name)
  for _, w in ipairs(WANTED) do if name:find(w, 1, true) then return true end end
  return false
end

local function show(title, o, all)
  local parts = {}
  for _, f in ipairs(fields(safe(function() return o:GetClass() end))) do
    if all or wanted(f.name) then
      parts[#parts + 1] = string.format("%s (%s%s) = %s", f.name, f.kind:gsub("Property$", ""), f.inner and " " .. f.inner or "", read(o, f))
    end
  end
  log_list(title, parts)
end

local function where(o)
  return safe(function() return place(o:K2_GetActorLocation()) end) or safe(function() return place(o:K2_GetComponentLocation()) end) or "?"
end

-- Felder einer Struktur, die in einer Liste steckt
local function inside(o)
  local parts = {}
  pcall(function()
    o:GetClass():ForEachProperty(function(p)
      if name_of(p:GetClass()) ~= "ArrayProperty" then return end
      local i = p:GetInner()
      if name_of(i:GetClass()) ~= "StructProperty" or is_point(name_of(i:GetStruct())) then return end
      local names = {}
      i:GetStruct():ForEachProperty(function(q) names[#names + 1] = name_of(q) .. " (" .. name_of(q:GetClass()) .. ")" end)
      parts[#parts + 1] = name_of(p) .. " = Liste aus " .. table.concat(names, ", ")
    end)
  end)
  return parts
end

return function()
  -- Offen ist, wo die Wege der Wasser- und Abwasserleitungen stehen. Je Art von Gerät und Kabel ein Beispiel.
  local seen, told, class = {}, {}, DCT.object("/Script/Engine.ActorComponent")
  for _, route in ipairs(DCT.find_all("DCTCableRouteComponent")) do
    local owner = safe(function() return route:GetOwner() end)
    if DCT.valid(owner) then
      local id = class_of(owner) .. "." .. name_of(route)
      seen[id] = (seen[id] or 0) + 1
      local c = class_of(owner)
      if not told[c] then
        told[c] = true
        show("Gerät " .. c, owner)
        local list = DCT.valid(class) and safe(function() return owner:K2_GetComponentsByClass(class) end)
        for i = 1, list and safe(function() return #list end) or 0 do
          local part = list[i]
          part = safe(function() return part.get and part:get() end) or part
          local pc = DCT.valid(part) and class_of(part) or ""
          if pc:find("DCT", 1, true) and pc ~= "DCTCableRouteComponent" and pc ~= "DCTCablePortComponent" then
            show(c .. " / " .. pc .. ":" .. name_of(part), part)
            local structs = inside(part)
            if #structs > 0 then log_list(c .. " / " .. pc .. " Listen", structs) end
          end
        end
      end
    end
  end
  local parts = {}
  for id, n in pairs(seen) do parts[#parts + 1] = id .. ": " .. n end
  table.sort(parts)
  log_list("Kabelwege", parts)
  log("fertig")
end
