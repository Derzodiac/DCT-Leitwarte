-- Leitwarte (Ordner und id: RackManager): Liste aller Racks, Mainframes und Speicher. Umbenennen, Modus, Gruppe und An/Aus ändern.
-- Pfeile merken nur vor. Geändert wird erst nach einer Vorschau, und immer mit den Funktionen des Spiels
-- (ServerRenameRack, ServerSetRackMode, ServerSetRackGroup, ServerSetRackPower), wie von Hand.
-- Die Zeilen benutzen Bausteine aus dem Inneren von DCT.ui (tree, list, top, controls, keep, button_at),
-- geprüft mit DCT ModKit 0.9.1. Nach einem Update des ModKits neu prüfen.

local L = require("lang")
local Map = require("mapmath")
local Cables = require("cables")
local Net = require("net")
local C = require("colors")
local Tools = require("tools")
local log_cables = require("cable_probe")

local MAX_NAME = 64     -- längere Namen werden nicht angenommen
local MAX_ROWS = 60     -- so viele Zeilen zeigt eine Vorschau höchstens
local FIRST_ROWS = 14   -- so viele Zeilen sind sofort da
local NEXT_ROWS = 6     -- so viele kommen danach je Schritt dazu (20 Schritte je Sekunde)
local GRID = 25         -- cm: ein Feld beim Bauen (BaquBuildSettings.DefaultGridCellSize)
local CHECK_MS = 1000   -- so lange nach dem Übernehmen wird geprüft, was das Spiel angenommen hat

local KINDS = { L"Mainframe", "Rack", L"Speicher" }
local KIND_FILTER = { L"Alle", "Mainframes", "Racks", L"Speicher" }
local GROUP_FILTER = { L"Alle", "A", "B", "C", "D", "E", "F", L"Ohne" }
local MODES = { [0] = L"Projekte", L"Mining", L"Cloud" }      -- Zahlen wie im Spiel (EDCTRackMode)
local MODE_NUMBER = { projects = 0, mining = 1, cloud = 2 }
local CLOUD = 2                                            -- nur anzeigen: Das Spiel schaltet Cloud über Verträge
local LAST_GROUP = 6                                       -- 0 keine Gruppe, 1 = A ... 6 = F
local WORK_ORDER = { L"Projekte", L"Mining", L"Cloud", L"Speicher" }
local STATUS = { off = L"ausgeschaltet", missing_parts = L"Teile fehlen", psu_overloaded = L"Netzteil überlastet",
  no_power = L"kein Strom", running = L"läuft", throttled = L"gedrosselt", no_network = L"kein Netzwerk",
  network_outage = L"Netzwerkausfall" }
local FIELDS = { "group", "mode", "power" }
local FIELD_NAME = { group = L"Gruppe", mode = L"Modus", power = L"Strom" }

local kind_filter, group_filter, search = 1, 1, ""
local picked = {}                     -- ausgewählte Geräte in der Reihenfolge der Klicks (Schlüssel)
local anchor = nil                    -- zuletzt angeklicktes Gerät: von hier aus wählt Shift + Klick
local draft = {}                      -- vorgemerkt: Schlüssel -> { mode, group, power }, nur was abweicht
local pattern = ""
local note = nil                      -- Hinweis im Fenster
local pending = nil                   -- Umbenennen wartet auf Bestätigung: { title, changes, undo }
local plan = nil                      -- Änderungen warten auf Bestätigung: { title, changes, undo }
local last = nil                      -- letzte Änderung, für Rückgängig: { names = ... } oder { settings = ... }
local world = 0                       -- zählt die geladenen Spielstände
local list_menu, name_menu, apply_menu, map_menu
local home = nil                      -- dahin geht es nach dem Umbenennen zurück: Liste oder Karte

-- Lesen --------------------------------------------------------------------------------------------

local function try(fn)
  local ok, v = pcall(fn)
  if ok then return v end
  return nil
end

local function custom_name(rack) return try(function() return DCT.value(rack.CustomRackName) end) end

local function kind_of(rack)
  local c = (try(function() return rack:GetClass():GetFName():ToString() end) or ""):lower()
  if c:find("storage", 1, true) then return 3 end
  if c:find("mainframe", 1, true) then return 1 end
  return 2
end

-- Damit "Rack 2" vor "Rack 10" steht: Zahlen werden zum Sortieren mit Nullen aufgefüllt.
local function sort_key(name)
  return (name:lower():gsub("%d+", function(d) return string.rep("0", 12 - #d) .. d end))
end

-- Im Spiel: 0 keine Gruppe, 1 = A, 2 = B, ...
local function group_name(g)
  if g < 1 then return L"Ohne Gruppe" end
  return L"Gruppe " .. (g <= 26 and string.char(64 + g) or tostring(g))
end

-- Alle Geräte, sortiert nach Gruppe (ohne Gruppe zuletzt), Art und Name.
local function all_racks()
  local out = {}
  for _, rack in ipairs(DCT.find_all("DCTServerRack")) do
    local info, custom = DCT.rack(rack), custom_name(rack)
    local key = try(function() return rack:GetFullName() end)
    if info and info.name and custom and key then
      local kind = kind_of(rack)
      local r = { rack = rack, key = key, name = info.name, custom = custom, kind = kind,
        auto = try(function() return DCT.value(rack.RackName) end) or info.name,
        group = math.tointeger(info.group) or 0,
        mode = kind ~= 3 and MODE_NUMBER[info.mode] or nil, power = info.on == true }
      r.work = kind == 3 and L"Speicher" or MODES[r.mode] or tostring(info.mode or L"unbekannt")
      r.model = KINDS[kind] .. (info.tier and string.format(" %s%d", kind == 3 and "S" or "T", info.tier) or "")
      r.status = tostring(info.status or L"unbekannt")
      r.state = STATUS[info.status] or tostring(info.status or L"unbekannt")
      r.order = string.format("%03d %d %s", r.group < 1 and 999 or r.group, kind, sort_key(r.name))
      out[#out + 1] = r
    end
  end
  table.sort(out, function(a, b)
    if a.order ~= b.order then return a.order < b.order end
    return a.key < b.key
  end)
  return out
end

-- Passt das Gerät zu den Filtern und zu jedem Wort der Suche?
local function visible(r)
  if kind_filter > 1 and r.kind ~= kind_filter - 1 then return false end
  if group_filter == #GROUP_FILTER then
    if r.group ~= 0 then return false end
  elseif group_filter > 1 and r.group ~= group_filter - 1 then
    return false
  end
  local text = (r.name .. " " .. r.model .. " " .. r.work .. " " .. (r.power and L"An" or L"Aus") .. " " .. r.state):lower()
  for word in search:lower():gmatch("%S+") do
    if not text:find(word, 1, true) then return false end
  end
  return true
end

local function picked_place(key)
  for i, k in ipairs(picked) do if k == key then return i end end
  return nil
end

local function clear_picked() picked, anchor = {}, nil end

-- Auswählen wie in Windows. how: nil nur dieses Gerät, "add" (Strg) dazu oder heraus, "range" (Shift) alles vom
-- zuletzt angeklickten bis zu diesem. order: Schlüssel aller Geräte in der Reihenfolge, in der man sie sieht.
local function choose(key, how, order)
  if how == "add" then
    local at = picked_place(key)
    if at then table.remove(picked, at) else picked[#picked + 1] = key end
    anchor = key
    return
  end
  if how == "range" then
    local from, to = nil, nil
    for i, k in ipairs(order) do
      if k == anchor then from = i end
      if k == key then to = i end
    end
    if from and to then
      picked = {}
      for i = from, to, from <= to and 1 or -1 do picked[#picked + 1] = order[i] end
      return                                         -- der Anfang bleibt, wie in Windows
    end
  end
  picked, anchor = { key }, key
end

-- Die ausgewählten Geräte in der Reihenfolge der Klicks. Verkaufte Geräte fallen heraus.
local function picked_racks(everything)
  local by_key, out, keys = {}, {}, {}
  for _, r in ipairs(everything) do by_key[r.key] = r end
  for _, k in ipairs(picked) do
    if by_key[k] then out[#out + 1] = by_key[k]; keys[#keys + 1] = k end
  end
  picked = keys
  return out
end

-- Muster -------------------------------------------------------------------------------------------

-- {n} Nummer, {n:02} Nummer mit Nullen, {old} jetziger Name, {auto} Name vom Spiel.
-- Gibt den neuen Namen zurück, oder nil und den Grund.
local function render(text, item, n)
  local bad = nil
  local out = text:gsub("{([^{}]*)}", function(token)
    if token == "n" then return tostring(n) end
    if token == "old" then return item.name end
    if token == "auto" then return item.auto end
    local width = token:match("^n:0?([1-9])$")
    if width then return string.format("%0" .. width .. "d", n) end
    bad = L"Unbekannter Platzhalter {" .. token .. "}"
    return ""
  end)
  if bad then return nil, bad end
  if text:gsub("{[^{}]*}", ""):find("[{}]") then return nil, L"Eine Klammer { oder } fehlt" end
  out = out:gsub("%c", ""):gsub("^%s+", ""):gsub("%s+$", "")
  if out == "" then return nil, L"Der neue Name wäre leer" end
  if (utf8.len(out) or #out) > MAX_NAME then return nil, L"Ein Name wäre länger als " .. MAX_NAME .. L" Zeichen" end
  return out
end

-- Ändern -------------------------------------------------------------------------------------------

-- changes: Liste von { rack, before, before_custom, to, label }
local function apply(changes)
  local done, failed = {}, 0
  if not DCT.game_state() or not DCT.has_authority() then return done, #changes end
  local player = DCT.player()
  if not DCT.valid(player) then return done, #changes end
  for _, c in ipairs(changes) do
    local ok, err = false, L"Gerät gibt es nicht mehr"
    if DCT.valid(c.rack) then
      if custom_name(c.rack) ~= c.before_custom then
        err = L"Name wurde inzwischen geändert"
      else
        ok, err = pcall(function() player:ServerRenameRack(c.rack, c.to) end)
        if ok and custom_name(c.rack) ~= c.to then ok, err = false, L"Das Spiel hat den Namen nicht übernommen" end
      end
    end
    if ok then
      done[#done + 1] = c
      DCT.log(L"Umbenannt: %s -> %s", c.before, c.label)
    else
      failed = failed + 1
      DCT.warn(L"Nicht umbenannt: %s -> %s: %s", c.before, c.label, tostring(err))
    end
  end
  return done, failed
end

-- Nimmt den Cursor aus dem Suchfeld. Solange er dort steht, meldet das ModKit Strg und Shift nicht.
local function leave_search(menu)
  local ok, err = pcall(function() (menu or list_menu).widget:SetKeyboardFocus() end)
  if not ok then DCT.warn(L"Suchfeld nicht verlassen: %s", tostring(err)) end
end

-- Fenster wechseln ---------------------------------------------------------------------------------

local function show(menu)
  if list_menu:is_open() then list_menu:close() end
  if name_menu:is_open() then name_menu:close() end
  if apply_menu:is_open() then apply_menu:close() end
  if map_menu:is_open() then map_menu:close() end
  if not menu:open() then DCT.log(L"Fenster nicht geöffnet: Es ist schon ein anderes Menü offen"); return end
  if menu == list_menu or menu == map_menu then leave_search(menu) end
end

-- Vormerken ----------------------------------------------------------------------------------------

local function group_letter(g)
  if g < 1 then return L"Ohne" end
  return g <= 26 and string.char(64 + g) or tostring(g)
end

local function value_text(field, v)
  if field == "group" then return group_letter(v) end
  if field == "mode" then return MODES[v] or "?" end
  return v and L"An" or L"Aus"
end

-- Was für das Gerät gilt, wenn alles Vorgemerkte übernommen ist
local function wanted(r, field)
  local d = draft[r.key]
  if d and d[field] ~= nil then return d[field] end
  return r[field]
end

local function mark(r, field, v)
  if r[field] == nil then return end                -- Speicher haben keinen Modus
  if field == "mode" and r.mode == CLOUD then return end
  local d = draft[r.key] or {}
  if v == r[field] then d[field] = nil else d[field] = v end
  draft[r.key] = next(d) ~= nil and d or nil
end

local function next_value(field, v, delta)
  if field == "power" then return not v end
  local count = field == "group" and LAST_GROUP + 1 or CLOUD   -- Modus: nur Projekte und Mining
  return (v + delta) % count
end

-- Entfernt Vormerkungen, die schon stimmen oder deren Gerät es nicht mehr gibt.
local function tidy(everything)
  local old = draft
  draft = {}
  for _, r in ipairs(everything) do
    for field, v in pairs(old[r.key] or {}) do mark(r, field, v) end
  end
end

-- Liste der Änderungen aus den Vormerkungen
local function drafted_changes(everything)
  local out = {}
  for _, r in ipairs(everything) do
    local d = draft[r.key]
    if d then
      local c = { rack = r.rack, name = r.name, from = {}, to = {} }
      for field, v in pairs(d) do c.from[field], c.to[field] = r[field], v end
      out[#out + 1] = c
    end
  end
  return out
end

local function describe(c)
  local parts = {}
  for _, f in ipairs(FIELDS) do
    if c.to[f] ~= nil then
      parts[#parts + 1] = string.format(L"%s: %s, neu: %s", FIELD_NAME[f], value_text(f, c.from[f]), value_text(f, c.to[f]))
    end
  end
  return table.concat(parts, "  |  ")
end

-- Übernehmen ---------------------------------------------------------------------------------------

local function read_now(rack, field)
  return try(function()
    if field == "group" then return math.tointeger(tonumber(rack.RackGroup)) end
    if field == "mode" then return math.tointeger(tonumber(rack.RackMode)) end
    return rack.bPoweredOn == true
  end)
end

local SEND = {
  group = function(player, rack, v) player:ServerSetRackGroup(rack, v) end,
  mode = function(player, rack, v) player:ServerSetRackMode(rack, v) end,
  power = function(player, rack, v) player:ServerSetRackPower(rack, v) end,
}

local function redraw_if_open() if list_menu:is_open() then list_menu.rm_redraw(true) end end

-- Prüft, was das Spiel angenommen hat, und meldet es.
local function check_result(sent, failed, is_undo)
  local done, queued, back, too_far = 0, 0, {}, false
  for _, c in ipairs(sent) do
    local inverse = { rack = c.rack, name = c.name, from = {}, to = {} }
    for _, f in ipairs(FIELDS) do
      if c.to[f] ~= nil then
        local now = DCT.valid(c.rack) and read_now(c.rack, f)
        local text = string.format(L"%s: %s von %s auf %s", c.name, FIELD_NAME[f], value_text(f, c.from[f]), value_text(f, c.to[f]))
        if now == c.to[f] then
          done = done + 1
          inverse.from[f], inverse.to[f] = c.to[f], c.from[f]
          DCT.log(L"Geändert: %s", text)
        elseif f == "mode" and try(function() return math.tointeger(tonumber(c.rack.PendingRackMode)) end) == c.to[f] then
          queued = queued + 1
          DCT.log(L"Wechselt später: %s", text)
        else
          failed = failed + 1
          if f == "power" then too_far = true end
          DCT.warn(L"Vom Spiel nicht übernommen: %s", text)
        end
      end
    end
    if next(inverse.to) ~= nil then back[#back + 1] = inverse end
  end
  if is_undo then
    if failed == 0 then last = nil end
  elseif #back > 0 then
    last = { settings = back }
  end
  note = string.format(L"%d geändert, %d wechseln später, %d nicht übernommen.", done, queued, failed)
  if too_far then note = note .. L" An/Aus klappt nur nah am Gerät." end
  DCT.log("%s", note)
  pcall(DCT.toast, note, failed == 0 and "success" or "warning")
  redraw_if_open()
end

local function run_plan()
  local p = plan
  plan = nil
  local sent, failed, player = {}, 0, DCT.player()
  if not DCT.game_state() or not DCT.has_authority() or not DCT.valid(player) then
    note = L"Nichts geändert: Das geht nur im eigenen Spiel."
    show(list_menu)
    return
  end
  for _, c in ipairs(p.changes) do
    local s = { rack = c.rack, name = c.name, from = c.from, to = {} }
    for _, f in ipairs(FIELDS) do
      if c.to[f] ~= nil then
        local ok, err = false, L"Gerät gibt es nicht mehr"
        if DCT.valid(c.rack) then
          if read_now(c.rack, f) ~= c.from[f] then
            err = L"wurde inzwischen geändert"
          else
            ok, err = pcall(SEND[f], player, c.rack, c.to[f])
          end
        end
        if ok then
          s.to[f] = c.to[f]
        else
          failed = failed + 1
          DCT.warn(L"Nicht geändert: %s, %s: %s", c.name, FIELD_NAME[f], tostring(err))
        end
      end
    end
    if next(s.to) ~= nil then sent[#sent + 1] = s end
  end
  if not p.undo then draft = {} end
  clear_picked()                                     -- damit die nächste Änderung nicht dieselben Geräte trifft
  note = L"Übernommen, wird geprüft ..."
  show(list_menu)
  local started_in = world
  DCT.after(CHECK_MS, function()
    if world == started_in then check_result(sent, failed, p.undo) end
  end)
end

local function run_pending()
  local p = pending
  pending = nil
  local done, failed = apply(p.changes)
  if p.undo then
    if failed == 0 then last = nil end
  elseif #done > 0 then
    last = { names = done }
  end
  clear_picked()
  note = string.format(L"%d umbenannt, %d nicht.", #done, failed)
  DCT.log("%s", note)
  pcall(DCT.toast, note, failed == 0 and "success" or "warning")
  show(home)
end

local function undo()
  home = list_menu
  if last.settings then
    plan = { title = L"Die letzten Änderungen zurücknehmen?", changes = last.settings, undo = true }
    show(apply_menu)
    return
  end
  local back = {}
  for _, c in ipairs(last.names) do
    back[#back + 1] = { rack = c.rack, before = c.label, before_custom = c.to, to = c.before_custom, label = c.before }
  end
  pending = { title = L"Die letzte Umbenennung zurücknehmen?", changes = back, undo = true }
  show(name_menu)
end

-- Bausteine ----------------------------------------------------------------------------------------

local CENTER, NO_MOUSE, VISIBLE, COLLAPSED = 2, 3, 0, 1
local CLEAR = { R = 0, G = 0, B = 0, A = 0 }
local count = 0

local function new(class, tree)
  count = count + 1
  local o = StaticConstructObject(StaticFindObject("/Script/UMG." .. class), tree, FName("Leitwarte_" .. class .. "_" .. count))
  if not DCT.valid(o) then error("could not create " .. class, 0) end
  return o
end

local function pad(l, t, r, b) return { Left = l, Top = t, Right = r, Bottom = b } end

local function put(line, widget, left, fill)
  local slot = line:AddChildToHorizontalBox(widget)
  slot:SetPadding(pad(left or 0, 0, 0, 0))
  slot:SetVerticalAlignment(CENTER)
  if fill then slot:SetSize({ SizeRule = 1, Value = 1 }) end
end

-- Ein Text, der sich ändern kann. set(text, color) schreibt nur, wenn sich etwas geändert hat.
local function label(tree, size, face, font)
  local s = DCT.ui.style()
  local l = { widget = DCT.ui.text(tree, "", size, s.Text, face), color = s.Text, text = "" }
  if font then
    l.widget.Font.FontObject = font
    l.widget.Font.TypefaceFontName = FName("None")     -- die Symbolschrift hat nur einen Schnitt
  end
  function l.set(text, color)
    if text ~= l.text then l.text = text; l.widget:SetText(FText(text)) end
    if color ~= l.color then
      l.color = color
      l.widget:SetColorAndOpacity({ SpecifiedColor = color, ColorUseRule = 0 })
    end
  end
  return l
end

local function fixed(tree, widget, width)
  local b = new("SizeBox", tree)
  b:SetWidthOverride(width)
  b:SetContent(widget)
  return b
end

-- Knopf ohne eigene Abfrage der Maus in jedem Schritt: bei über 100 Zeilen wären das zu viele.
local function quiet_button(m, line, text, left, fn)
  local c = m:button_at(function(w) put(line, w, left) end, text, "Secondary", fn, DCT.ui.style().ControlHeightSmall)
  c.fill = nil
  return c
end

-- "< Wert >" mit fester Breite, damit die Spalten untereinander stehen. Gibt den Text in der Mitte zurück.
local function selector(m, line, left, width, change)
  quiet_button(m, line, "<", left, function() change(-1) end)
  local l = label(m.tree, DCT.ui.style().SmallSize, "SemiBold")
  local middle = DCT.ui.box(m.tree, CLEAR, CLEAR, 0, 0, pad(0, 0, 0, 0))
  middle:SetHorizontalAlignment(CENTER)
  middle:SetVerticalAlignment(CENTER)
  middle:SetContent(l.widget)
  put(line, fixed(m.tree, middle, width), 4)
  quiet_button(m, line, ">", 4, function() change(1) end)
  return l
end

-- Farben der Gruppen A bis F, aus einem Bild des Spiels gemessen. D, E und F waren dort ausgegraut und sind
-- zurückgerechnet, sie können leicht abweichen.
local GROUP_COLORS = {
  { R = 0.117, G = 0.262, B = 1.000, A = 1 },   -- A
  { R = 1.000, G = 0.156, B = 0.515, A = 1 },   -- B
  { R = 0.021, G = 0.610, B = 0.610, A = 1 },   -- C
  { R = 0.871, G = 0.672, B = 0.080, A = 1 },   -- D
  { R = 0.352, G = 0.753, B = 0.100, A = 1 },   -- E
  { R = 1.000, G = 0.188, B = 0.127, A = 1 },   -- F
}
-- Zeichen in der Symbolschrift des Spiels, aus seiner eigenen Liste: rocket_launch, bitcoin, Cloud und Label
local MODE_ICON = { [0] = utf8.char(0xEB9B), utf8.char(0xEBC5), utf8.char(0xE2C2) }
local GROUP_ICON = utf8.char(0xE892)
-- Farben dazu aus dem Stil des Spiels (ModeProjects, ModeMining, ModeCloud)
local MODE_COLOR = { [0] = { R = 0.3515, G = 0.1559, B = 1, A = 1 }, { R = 1, G = 0.2874, B = 0.0296, A = 1 }, { R = 0.0343, G = 0.6514, B = 0.1878, A = 1 } }
local TINT = 0.22            -- Deckkraft der farbigen Fläche hinter dem Buchstaben, aus einem Bild des Spiels gemessen
local font_told = false

local function tinted(c) return { R = c.R, G = c.G, B = c.B, A = TINT } end

-- Die Symbolschrift des Spiels, oder nil. Ohne sie steht im Kästchen nur der Text.
local function icon_font()
  local font = try(function()
    local f = DCT.object("/Game/DCT/UI/DA_DCT_UIStyle.DA_DCT_UIStyle").IconFont
    return DCT.valid(f) and f or nil
  end)
  if not font_told then
    font_told = true
    DCT.log(L"Symbolschrift: %s", font and try(function() return font:GetFullName() end) or L"nicht gefunden")
  end
  return font
end

-- "< [Kästchen] >" für Modus oder Gruppe, so wie in der Rack-Ansicht des Spiels. set(value, changed) zeigt einen
-- Wert, nil steht für keinen. Vorgemerktes hat ein gelbes Kästchen.
local function chip(m, line, left, field, change)
  local s, font = DCT.ui.style(), icon_font()
  quiet_button(m, line, "<", left, function() change(-1) end)
  local inside = new("HorizontalBox", m.tree)
  local icon = font and label(m.tree, s.BodySize, "Regular", font)
  if icon then put(inside, icon.widget, 0) end
  local text, plate = label(m.tree, s.SmallSize, "SemiBold"), nil
  if field == "group" then
    plate = DCT.ui.box(m.tree, CLEAR, CLEAR, 4, 0, pad(7, 1, 7, 1))
    plate:SetContent(text.widget)
  end
  put(inside, plate or text.widget, icon and 6 or 0)
  local box = DCT.ui.box(m.tree, s.InputFill, s.InputOutline, s.SmallCornerRadius, 1, pad(0, 0, 0, 0))
  box:SetHorizontalAlignment(CENTER)
  box:SetVerticalAlignment(CENTER)
  box:SetContent(inside)
  local size = fixed(m.tree, box, field == "mode" and 126 or 78)
  size:SetHeightOverride(s.ControlHeightSmall)
  put(line, size, 4)
  quiet_button(m, line, ">", 4, function() change(1) end)
  local c = { text = text, icon = icon, box = box }
  function c.set(v, changed)
    if c.drawn and c.v == v and c.changed == changed then return end
    c.drawn, c.v, c.changed = true, v, changed
    local color = v and (field == "mode" and MODE_COLOR[v] or field == "group" and GROUP_COLORS[v]) or nil
    if icon then icon.set(color and (field == "mode" and MODE_ICON[v] or GROUP_ICON) or "", color or s.Text) end
    text.set(v and value_text(field, v) or "-", plate and color or changed and s.Warning or s.Text)
    if plate then plate:SetBrushColor(color and tinted(color) or CLEAR) end
    box:SetBrushColor(changed and tinted(s.Warning) or s.InputFill)
  end
  return c
end

-- Liste --------------------------------------------------------------------------------------------

-- Zum Beispiel "33 Geräte: 31 Projekte, 2 Cloud"
local function summary(racks)
  local number, parts, known = {}, {}, {}
  for _, r in ipairs(racks) do number[r.work] = (number[r.work] or 0) + 1 end
  for _, w in ipairs(WORK_ORDER) do
    known[w] = true
    if number[w] then parts[#parts + 1] = number[w] .. " " .. w end
  end
  for w, n in pairs(number) do if not known[w] then parts[#parts + 1] = n .. " " .. w end end
  return string.format(L"%d Geräte: %s", #racks, table.concat(parts, ", "))
end

local function step(value, delta, n) return (value - 1 + delta) % n + 1 end

local view = nil        -- was das offene Listenfenster gerade zeigt
local bulk = {}         -- Werte der Zeile "Auswahl"

local function redraw(keep)
  view.scroll = keep and try(function() return list_menu.list:GetScrollOffset() end) or 0
  list_menu:refresh()
end

local function selected()
  local out = {}
  for _, k in ipairs(picked) do
    local r = view.by_key[k]
    if r then out[#out + 1] = r end
  end
  return out
end

-- Schreibt alles neu, was sich durch Klicks ändert. Baut keine Zeile neu, darum springt auch nichts.
local function update_texts()
  local s = DCT.ui.style()
  local card = s.panels[1] and s.panels[1].fill or s.InputFill
  local bright = s.panels[3] and s.panels[3].fill or s.InputOutline
  local place = {}
  for i, k in ipairs(picked) do place[k] = i end
  for _, row in ipairs(view.rows) do
    local r, d = row.r, draft[row.r.key] or {}
    row.number.set(place[r.key] and (L"Nr. " .. place[r.key]) or "", s.AccentBright)
    if row.mode then row.mode.set(wanted(r, "mode"), d.mode ~= nil) end
    row.group.set(wanted(r, "group"), d.group ~= nil)
    row.power.set(value_text("power", wanted(r, "power")),
      d.power ~= nil and s.Warning or (r.power and s.Success or s.Danger))
    local fill = (place[r.key] or row == view.hovered) and bright or card
    if fill ~= row.fill then row.fill = fill; row.card:SetBrushColor(fill) end
  end
  local drafts = 0
  for _ in pairs(draft) do drafts = drafts + 1 end
  view.hint.set(note or L"Klick: nur dieses Gerät.   Strg + Klick: dazu.   Shift + Klick: alles bis hierher.", note and s.Text or s.TextSubtle)
  view.info.set(string.format(L"%d von %d Geräten, %d ausgewählt, %d vorgemerkt (gelb).",
    #view.shown, #view.everything, #picked, drafts), s.TextSubtle)
  view.kind.set(KIND_FILTER[kind_filter], s.Text)
  view.group.set(GROUP_FILTER[group_filter], s.Text)
  view.bulk_mode.set(bulk.mode, false)
  view.bulk_group.set(bulk.group, false)
  if view.apply then
    local text = L"Übernehmen (" .. drafts .. ")"
    if text ~= view.apply_text then view.apply_text = text; view.apply.text:SetText(FText(text)) end
  end
end

local function pick(r, how)
  local order = {}
  for i, x in ipairs(view.shown) do order[i] = x.key end
  choose(r.key, how, order)
  leave_search()
  note, bulk = nil, {}
  update_texts()
end

local function change_row(r, field, delta)
  note = nil
  if field == "mode" and r.mode == CLOUD then
    note = L"Cloud wird im Spiel über Verträge geregelt und hier nur angezeigt."
  else
    mark(r, field, next_value(field, wanted(r, field), delta))
  end
  update_texts()
end

local function change_selected(field, delta, value)
  local racks = selected()
  if #racks == 0 then note = L"Klick zuerst die Geräte an, die du ändern willst."; update_texts(); return end
  if value == nil then
    if bulk[field] == nil then value = delta > 0 and 0 or next_value(field, 0, -1)
    else value = next_value(field, bulk[field], delta) end
    bulk[field] = value
  end
  for _, r in ipairs(racks) do mark(r, field, value) end
  note = nil
  update_texts()
end

local function add_row(m, r)
  local s = DCT.ui.style()
  local p = s.panels[1] or { fill = s.InputFill, outline = s.InputOutline }
  local line, names = new("HorizontalBox", m.tree), new("VerticalBox", m.tree)
  local row = { r = r, fill = p.fill }
  names:AddChildToVerticalBox(DCT.ui.text(m.tree, r.name, s.BodySize, s.Text, "SemiBold"))
  names:AddChildToVerticalBox(DCT.ui.text(m.tree, r.model .. ", " .. r.state, s.CaptionSize, s.TextMuted, "Regular"))
  put(line, names, 0, true)
  row.number = label(m.tree, s.SmallSize, "SemiBold")
  put(line, row.number.widget, 12)
  if r.mode ~= nil then row.mode = chip(m, line, 16, "mode", function(d) change_row(r, "mode", d) end) end
  row.group = chip(m, line, 16, "group", function(d) change_row(r, "group", d) end)
  local button = m:button_at(function(w) put(line, fixed(m.tree, w, 72), 16) end, "", "Secondary",
    function() change_row(r, "power", 1) end, s.ControlHeightSmall)
  button.fill = nil
  row.power = { text = "", color = nil }
  function row.power.set(text, color)
    if text ~= row.power.text then row.power.text = text; button.text:SetText(FText(text)) end
    if color ~= row.power.color then
      row.power.color = color
      button.text:SetColorAndOpacity({ SpecifiedColor = color, ColorUseRule = 0 })
    end
  end
  row.card = DCT.ui.box(m.tree, p.fill, p.outline, s.SmallCornerRadius, 1, pad(16, 6, 12, 6))
  row.card:SetVerticalAlignment(CENTER)
  row.card:SetVisibility(VISIBLE)
  row.card:SetContent(line)
  -- Nach den Knöpfen eingetragen: Ein Klick auf einen Knopf trifft den Knopf, sonst die ganze Zeile.
  m.controls[#m.controls + 1] = { box = row.card, fn = function() pick(r) end, pick = function(how) pick(r, how) end }
  local gap = new("Border", m.tree)
  gap:SetBrushColor(CLEAR)
  gap:SetPadding(pad(0, 3, 12, 3))
  gap:SetContent(row.card)
  m.list:AddChild(gap)
  view.rows[#view.rows + 1] = row
end

-- Baut die nächsten Zeilen. So bleibt das Spiel auch bei über 100 Geräten flüssig.
local function add_rows(m, amount)
  for _ = 1, amount do
    local r = view.shown[#view.rows + 1]
    if not r then break end
    if r.group ~= view.section then
      view.section = r.group
      m:section(group_name(r.group))
      m:text(summary(view.groups[r.group]))
    end
    add_row(m, r)
  end
  update_texts()
  if #view.rows == #view.shown and view.scroll and view.scroll > 0 then
    local offset = view.scroll
    try(function() m.list:SetScrollOffset(offset) end)
  end
  if #view.rows == #view.shown then view.scroll = nil end
end

-- Der Teil über der Liste: Filter und die Zeile für alle ausgewählten Geräte. Er scrollt nicht mit.
local function build_top(m)
  local s = DCT.ui.style()
  local before = {}
  for _, c in ipairs(m.controls) do before[c] = true end

  local function line_of(top)
    local line = new("HorizontalBox", m.tree)
    m.top:AddChildToVerticalBox(line):SetPadding(pad(0, top, 0, 0))
    return line
  end
  local function caption(line, text, left) put(line, DCT.ui.text(m.tree, text, s.SmallSize, s.TextSubtle, "Regular"), left) end

  local filters = line_of(12)
  caption(filters, L"Zeigen:  Art", 0)
  view.kind = selector(m, filters, 8, 110, function(d) kind_filter, note = step(kind_filter, d, #KIND_FILTER), nil; redraw() end)
  caption(filters, L"Gruppe", 28)
  view.group = selector(m, filters, 8, 56, function(d) group_filter, note = step(group_filter, d, #GROUP_FILTER), nil; redraw() end)
  quiet_button(m, filters, L"Karte öffnen", 28, function() note = nil; show(map_menu) end)

  local all = line_of(8)
  caption(all, L"Auswahl ändern:  Modus", 0)
  view.bulk_mode = chip(m, all, 8, "mode", function(d) change_selected("mode", d) end)
  caption(all, L"Gruppe", 28)
  view.bulk_group = chip(m, all, 8, "group", function(d) change_selected("group", d) end)
  quiet_button(m, all, L"Einschalten", 28, function() change_selected("power", 1, true) end)
  quiet_button(m, all, L"Ausschalten", 8, function() change_selected("power", 1, false) end)

  local hint = line_of(10)
  view.hint = label(m.tree, s.SmallSize, "Regular")
  put(hint, view.hint.widget, 0, true)
  local info = line_of(2)
  view.info = label(m.tree, s.SmallSize, "Regular")
  put(info, view.info.widget, 0, true)

  for _, c in ipairs(m.controls) do if not before[c] then m.keep[c] = true end end   -- bleibt beim Neuzeichnen
end

local function build_list(m)
  local everything = all_racks()
  view.everything, view.shown, view.groups, view.rows, view.by_key = everything, {}, {}, {}, {}
  view.section, view.hovered, view.apply_text = nil, nil, nil
  for _, r in ipairs(everything) do
    view.by_key[r.key] = r
    if visible(r) then
      view.shown[#view.shown + 1] = r
      view.groups[r.group] = view.groups[r.group] or {}
      table.insert(view.groups[r.group], r)
    end
  end
  picked_racks(everything)
  tidy(everything)

  m:button(L"Schließen", "Secondary", function() list_menu:close() end)
  if last then m:button(L"Rückgängig", "Secondary", undo) end
  m:button(L"Umbenennen", "Secondary", function()
    if #picked == 0 then note = L"Klick zuerst mindestens ein Gerät an."; update_texts(); return end
    note, pending, home = nil, nil, list_menu
    show(name_menu)
  end)
  view.apply = m:button(L"Übernehmen (0)", "Primary", function()
    local changes = drafted_changes(view.everything)
    if #changes == 0 then note = L"Es ist nichts vorgemerkt."; update_texts(); return end
    note = nil
    plan = { title = #changes .. L" Geräte wirklich ändern?", changes = changes }
    show(apply_menu)
  end)

  if #view.shown == 0 then m:text(L"Kein Gerät passt zu Suche und Filter.") end
  add_rows(m, FIRST_ROWS)

  -- Läuft 20-mal je Sekunde: baut fehlende Zeilen und hebt die Zeile unter der Maus hervor.
  local ticks = 0
  m.controls[#m.controls + 1] = { update = function()
    if #view.rows < #view.shown then add_rows(m, NEXT_ROWS); return end
    ticks = ticks + 1
    if ticks % 3 ~= 0 then return end
    local now = nil
    for _, row in ipairs(view.rows) do if row.card:IsHovered() then now = row; break end end
    if now ~= view.hovered then view.hovered = now; update_texts() end
  end }
end

list_menu = DCT.ui.menu({
  title = "Leitwarte", width = 1170, height = 760, close_button = false,
  build = function(m)
    if not m.field then                              -- Fenster geht gerade auf, sonst nur neu zeichnen
      view, bulk = {}, {}
      m:input(L"Suchen, z. B. Mainframe oder Cloud", function(text)
        search, note = text, nil
        redraw()
      end, search)
      build_top(m)
    end
    build_list(m)
  end,
})
list_menu.rm_redraw = redraw

apply_menu = DCT.ui.menu({
  title = L"Änderungen übernehmen", width = 820, height = 640, close_button = false,
  build = function(m)
    m:text(plan.title)
    local mining, off, power = false, 0, false
    for _, c in ipairs(plan.changes) do
      if c.to.mode == 1 then mining = true end
      if c.to.power ~= nil then power = true end
      if c.to.power == false then off = off + 1 end
    end
    if off > 0 then m:text(L"Achtung: " .. off .. L" Geräte werden ausgeschaltet.") end
    if mining then m:text(L"Mining beginnt immer mit einer Aufwärmzeit.") end
    if power then m:text(L"An/Aus klappt nur, wenn du nah am Gerät stehst. Sonst lehnt das Spiel es ab.") end
    for i = 1, math.min(#plan.changes, MAX_ROWS) do m:item(plan.changes[i].name, describe(plan.changes[i])) end
    if #plan.changes > MAX_ROWS then m:text(L"... und " .. #plan.changes - MAX_ROWS .. L" weitere") end
    m:button(L"Abbrechen", "Secondary", function() plan = nil; show(list_menu) end)
    if not plan.undo then
      m:button(L"Vormerkungen löschen", "Secondary", function() plan, draft = nil, {}; show(list_menu) end)
    end
    m:button(L"Jetzt übernehmen", "Primary", run_plan)
  end,
})

-- Karte --------------------------------------------------------------------------------------------

local MAP_W, MAP_H = 1190, 690
local MARGIN = 14            -- Rand um die Halle in Bildpunkten
local METER = 100            -- cm
local LEVEL_GAP = 150        -- cm: Stehen Geräte so viel höher als andere, gilt das als eigene Ebene
local PLAYER_HALF = 90       -- cm: Die Spielfigur wird in ihrer Mitte gemessen, nicht am Boden
local LOWEST = 40            -- cm halbe Höhe: Flacheres (Kabelrinnen, Wandborde) steht nicht auf dem Boden
local CLIP = 1               -- EWidgetClipping::ClipToBounds
-- Manche Racks haben im Spiel keine feste Stellfläche eingetragen, nur den Platzhalter 50 x 50 x 50. Gemessen an den
-- Abständen im Spielstand belegen sie 3 x 4 Felder: 75 cm breit, 100 cm tief. X ist die Tiefe, Y die Breite.
local RACK_HALF = { x = 50, y = 37.5 }
local COLORS = {             -- Farbe je Art: normal und unter der Maus
  { fill = { R = 0.13, G = 0.05, B = 0.36, A = 1 }, hover = { R = 0.24, G = 0.11, B = 0.60, A = 1 }, text = { R = 0.55, G = 0.40, B = 1, A = 1 } },
  { fill = { R = 0.02, G = 0.13, B = 0.36, A = 1 }, hover = { R = 0.05, G = 0.26, B = 0.62, A = 1 }, text = { R = 0.20, G = 0.55, B = 1, A = 1 } },
  { fill = { R = 0.01, G = 0.18, B = 0.14, A = 1 }, hover = { R = 0.03, G = 0.34, B = 0.26, A = 1 }, text = { R = 0.10, G = 0.80, B = 0.60, A = 1 } },
}
local PICKED = { fill = { R = 1, G = 0.62, B = 0.06, A = 1 }, hover = { R = 1, G = 0.78, B = 0.30, A = 1 }, text = { R = 0.01, G = 0.01, B = 0.02, A = 1 } }
local FLOOR = { R = 0.012, G = 0.022, B = 0.045, A = 1 }
local LINE = { R = 0.10, G = 0.22, B = 0.42, A = 0.40 }           -- Bau-Raster
local LINE_FAR = { R = 0.10, G = 0.22, B = 0.42, A = 0.16 }       -- blasser, wenn die Felder sehr klein sind
local CELL_SMALL = 9         -- Bildpunkte: kleinere Felder zählen als sehr klein
local WHEEL_REST = 10        -- Ruhestellung der Rolle, die das Mausrad meldet
local WHEEL_SPEED = 0.05     -- sehr klein, damit sich die Karte beim Rollen nicht sichtbar verschiebt
local WHEEL_NOTCH = 1.6      -- so weit bewegt eine Raste die Rolle (32 Bildpunkte im Spiel mal WHEEL_SPEED)
local ZOOM_STEP, ZOOM_MAX = 1.25, 12
local SMALL_HALF = 22        -- cm: So groß ist ein Verteiler mindestens, halbe Seite. Das Spiel nennt für ihn keine Größe
local DARKEST = 0.25         -- dunklere Leitungsfarben aus dem Spiel werden aufgehellt, sonst sieht man sie nicht
local DECOR_MAX = 200        -- cm, halbe Seite: Größeres kann keine Einrichtung sein, dann stimmt die Messung nicht
local LETTER = 0.76           -- Breite eines Buchstabens im Verhältnis zur Schriftgröße, an einem Bild des Spiels gemessen
local LINE_LETTERS = 136     -- so viele Buchstaben passen in die Hinweiszeile
local LEGEND_W, LEGEND_SIZE = 915, 12
local FIRST_WORK, WORK = 0.08, 0.012   -- Sekunden: so lange wird beim Neuzeichnen und danach je Schritt gearbeitet
local OVER = 300             -- Bildpunkte: so weit wird über den Rand hinaus gezeichnet, damit beim Ziehen nichts fehlt
local DRAG_FROM = 4          -- Bildpunkte: weniger ist nur ein Klick ins Leere
local FILL = 0               -- EHorizontalAlignment und EVerticalAlignment ::Fill
local CHILDREN_ONLY = 4      -- ESlateVisibility::SelfHitTestInvisible: nur der Inhalt nimmt die Maus an
local FRAME_X, FRAME_Y = -606, -303   -- linke obere Ecke der Karte, von der Mitte des Bildschirms aus gemessen
local THING = { R = 0.035, G = 0.042, B = 0.055, A = 1 }

local map = nil              -- was die offene Karte gerade zeigt
local shown = { true, true, true, true, true, true, true }   -- je Sorte: eingeblendet? Bleibt gemerkt
local shown_shelves, shown_towers = true, true
local map_turn = 0           -- mit "Drehen" eingestellt, bleibt gemerkt
local cables_logged = false  -- dasselbe für die Kabel
local logged = false         -- Maße nur einmal je Spielstand ins Log schreiben

local function player_place()
  return try(function()
    local pc = DCT.player()
    local l = pc:K2_GetPawn():K2_GetActorLocation()
    return { x = l.X + 0, y = l.Y + 0, z = l.Z + 0, yaw = pc:GetControlRotation().Yaw + 0 }
  end)
end

local function class_name(o) return try(function() return o:GetClass():GetFName():ToString() end) end

-- Fläche eines Objekts am Boden: Mitte, halbe Größe und Drehung
local function foot_of(actor, half, middle)
  return try(function()
    local l, yaw = actor:K2_GetActorLocation(), actor:K2_GetActorRotation().Yaw + 0
    local t, mx, my = math.rad(yaw), middle and middle.x or 0, middle and middle.y or 0
    return { cx = l.X + mx * math.cos(t) - my * math.sin(t), cy = l.Y + mx * math.sin(t) + my * math.cos(t),
      hx = half.x, hy = half.y, yaw = yaw }, l.Z + 0
  end)
end

-- Stellfläche aus der Bauanleitung des Spiels, oder nil beim Platzhalter
local function size_of(def)
  return try(function()
    local e, c = def.FootprintExtent, def.FootprintCenter
    if def.bAutoFootprint and e.X == 50 and e.Y == 50 and e.Z == 50 then return nil end
    return { auto = def.bAutoFootprint == true, x = e.X + 0, y = e.Y + 0, z = e.Z + 0, middle = { x = c.X + 0, y = c.Y + 0 } }
  end)
end

-- Steht im Spiel "auto", dann ist die Größe am Modell gemessen, mit Rohren und Kanten, und größer als die belegten
-- Felder. Hier wird sie auf ganze Felder gebracht. Ob es gerade oder ungerade viele sind, verrät der Platz: Bei einer
-- ungeraden Zahl liegt die Mitte in einem Feld, sonst auf einer Linie des Rasters.
local function on_grid(actor, size)
  return try(function()
    local l, yaw = actor:K2_GetActorLocation(), actor:K2_GetActorRotation().Yaw % 180
    local hx, hy = size.x, size.y
    if math.abs(yaw - 90) < 1 then hx, hy = hy, hx elseif yaw > 1 and yaw < 179 then return nil end
    local function cells(half, at)
      local n, part = math.floor((2 * half + 5) / GRID), (at / GRID) % 1
      local odd = math.abs(part - 0.5) < 0.02
      local even = part < 0.02 or part > 0.98
      if (odd and n % 2 == 0) or (even and n % 2 == 1) then n = n - 1 end
      return math.max(1, n) * GRID / 2
    end
    return { cx = l.X + 0, cy = l.Y + 0, hx = cells(hx, l.X), hy = cells(hy, l.Y), yaw = 0 }
  end)
end

-- Einrichtung wie Sofa oder Automat: Dafür nennt das Spiel keine Größe, also zählt, wie viel Platz das Modell braucht.
local function measured(actor)
  local o, e = {}, {}
  if not pcall(function() actor:GetActorBounds(true, o, e, false) end) or not (o.X and e.X) then return nil end
  if e.X < 5 or e.Y < 5 or e.X > DECOR_MAX or e.Y > DECOR_MAX then return nil end
  return { cx = o.X + 0, cy = o.Y + 0, hx = e.X + 0, hy = e.Y + 0, yaw = 0 }
end

-- Regal oder Wand? Nach den Namen in der Bauliste des Spiels. CableTrayHigh (hoch an der Wand) bleibt weg.
local function part_of_building(name)
  local n = name:gsub("^DA_Build_", "")
  if n == "CableTrayHigh" or n == "SupplyShelf" then return nil end
  if n:find("^Wall[%a]*Shelf") or n:find("^RepeaterWall%a*Shelf") or n == "RepeaterShelf" then return "shelf", C.SHELF.wall end
  if n:find("^CableShelf") or n:find("^PipeShelf") or n:find("^CableTray") or n:find("^Repeater%a+Shelf") then return "shelf", C.SHELF.floor end
  if n:find("^Wall%d") then return "wall", C.WALL end
  if n:find("^Shield") then return "wall", C.SHIELD end
  return nil
end

-- Alles Gebaute: Größe je Klasse, und die Objekte, die am Boden stehen
local function read_built()
  local sizes, known, things, titles, names = {}, {}, {}, {}, {}
  for _, manager in ipairs(DCT.find_all("BaquBuildManager")) do
    for i = 1, try(function() return #manager.Placed end) or 0 do
      local r = try(function() return manager.Placed[i] end)
      local actor, def = r and try(function() return r.Actor end), r and try(function() return r.Definition end)
      if DCT.valid(actor) and DCT.valid(def) then
        local name = try(function() return def:GetFName():ToString() end) or "?"
        if known[name] == nil then
          known[name] = size_of(def) or false
          local class = class_name(actor)
          if class and known[name] then sizes[class] = known[name] end
          local title = try(function() return DCT.value(def.DisplayName) end)
          names[name] = type(title) == "string" and title:find("%S") and title or nil
          if class then titles[class] = names[name] end
        end
        local what, color = part_of_building(name)
        if known[name] and (what or known[name].z >= LOWEST) then
          things[#things + 1] = { actor = actor, size = known[name], what = what, color = color, title = names[name] }
        elseif not known[name] and not what and not name:find("Part_", 1, true) then
          things[#things + 1] = { actor = actor, title = names[name] }
        end
      end
    end
  end
  return sizes, things, titles
end

-- Die Baufläche, auf der die meisten Geräte stehen: x1, y1, x2, y2 in cm
local function read_hall(items)
  local best, most = nil, 0
  for _, zone in ipairs(DCT.find_all("BaquBuildZone")) do
    local o, e = {}, {}
    if pcall(function() zone:GetActorBounds(false, o, e, false) end) and o.X and e.X then
      local h, n = { x1 = o.X - e.X, y1 = o.Y - e.Y, x2 = o.X + e.X, y2 = o.Y + e.Y }, 0
      for _, it in ipairs(items) do
        if it.foot.cx >= h.x1 and it.foot.cx <= h.x2 and it.foot.cy >= h.y1 and it.foot.cy <= h.y2 then n = n + 1 end
      end
      if n > most then best, most = h, n end
    end
  end
  return best
end

-- Rechteck um alle Geräte einer Ebene mit einem Meter Rand, auf ganze Meter gerundet
local function around(items, level)
  local h = { x1 = math.huge, y1 = math.huge, x2 = -math.huge, y2 = -math.huge }
  for _, it in ipairs(items) do
    if it.level == level then
      h.x1, h.y1 = math.min(h.x1, it.foot.cx), math.min(h.y1, it.foot.cy)
      h.x2, h.y2 = math.max(h.x2, it.foot.cx), math.max(h.y2, it.foot.cy)
    end
  end
  if h.x1 > h.x2 then return nil end
  return { x1 = math.floor(h.x1 / METER - 1) * METER, y1 = math.floor(h.y1 / METER - 1) * METER,
    x2 = math.ceil(h.x2 / METER + 1) * METER, y2 = math.ceil(h.y2 / METER + 1) * METER }
end

-- Liest, wo jedes Gerät steht, und teilt nach der Höhe in Ebenen ein.
local function read_map()
  local v = { items = {}, things = {}, missing = 0, levels = 0, level = 1, zoom = 1, pan_u = 0, pan_v = 0, player = player_place() }
  local sizes, built, titles = read_built()
  v.titles = titles
  local racks, guessed = {}, 0
  v.everything = all_racks()
  for _, r in ipairs(v.everything) do
    local class = class_name(r.rack)
    local size = sizes[class]
    if class then racks[class] = true end
    local foot, z = foot_of(r.rack, size or RACK_HALF, size and size.middle), try(function() return r.rack:K2_GetActorLocation().Z + 0 end)
    if foot and z then v.items[#v.items + 1] = { r = r, z = z, foot = foot } else v.missing = v.missing + 1 end
    if not size then guessed = guessed + 1 end
  end
  local by_height = { table.unpack(v.items) }
  table.sort(by_height, function(a, b) return a.z < b.z end)
  local before, nearest, floors = nil, math.huge, {}
  for _, it in ipairs(by_height) do
    if not before or it.z - before > LEVEL_GAP then v.levels = v.levels + 1; floors[v.levels] = it.z end
    before, it.level = it.z, v.levels
    local away = v.player and math.abs(it.z - (v.player.z - PLAYER_HALF)) or math.huge
    if away < nearest then nearest, v.level = away, it.level end
  end
  v.hall, v.sizes, v.floors = read_hall(v.items), sizes, floors
  -- Alles andere am Boden, zur Orientierung
  for _, t in ipairs(built) do
    if not racks[class_name(t.actor) or ""] then
      local key = not t.what and try(function() return t.actor:GetFullName() end)
      local foot = not t.size and measured(t.actor) or t.size and (t.size.auto and on_grid(t.actor, t.size) or foot_of(t.actor, t.size, t.size.middle))
      local z = foot and try(function() return t.actor:K2_GetActorLocation().Z + 0 end)
      for level, floor in ipairs(floors) do
        -- Wandregale hängen über dem Boden, darum reicht ihre Ebene nach oben weiter.
        if z and z - floor >= -LEVEL_GAP and z - floor <= (t.what == "shelf" and 2 * LEVEL_GAP or LEVEL_GAP) then
          v.things[#v.things + 1] = { foot = foot, level = level, what = t.what, color = t.color, key = key, title = t.title }
          break
        end
      end
    end
  end
  -- Feste Ausrichtung, egal wohin du schaust: Die lange Seite der Rack-Reihen liegt quer.
  local a = around(v.items, v.level)
  v.angle = a and a.x2 - a.x1 > a.y2 - a.y1 and 90 or 0
  if not logged then
    logged = true
    local h = v.hall
    DCT.log(L"Karte: %d Geräte, %d ohne Standort, %d mit angenommener Größe, %d Ebenen, %d andere Objekte, Halle %s", #v.items,
      v.missing, guessed, v.levels, #v.things, h and string.format("%.0f x %.0f cm", h.x2 - h.x1, h.y2 - h.y1) or L"nicht gefunden")
  end
  return v
end

-- Die Werkzeuge der Karte: Fehlersuche, Ausfall-Vorschau und Suche. Die Funktionen stehen weiter unten.
local T = { W = 380, ROW = 46, HEAD = 28, MOST = 60 }

function T.title(g) return Net.title(map.net, g, Cables.device_name) end

-- Kürzt einen Text auf so viele Buchstaben, wie in eine Zeile passen.
function T.cut(text, letters)
  if (utf8.len(text) or 0) <= letters then return text end
  return text:sub(1, utf8.offset(text, letters - 1) - 1) .. "..."
end

local function rack_text(r)
  local parts = Net.sources(map.net, { r.key }, Cables.NAMES, Cables.device_name)
  if #parts == 0 then return r.name .. L" hat keine Leitung." end
  return r.name .. L" hängt an: " .. table.concat(parts, "; ") .. "."
end

local function group_text(g)
  local used, keys, counts, same = {}, {}, {}, true
  for i, node in ipairs(g.nodes) do
    keys[i] = node.key
    local seen, n = {}, 0
    for _, l in ipairs(map.net.from[node.key] or {}) do
      local id = l.outlet or l
      if not seen[id] then seen[id] = true; n = n + 1 end
    end
    local all = Cables.outlet_count(node)
    if g.look == "tower" and node.group and all > 0 then
      counts[#counts + 1] = string.format("%d/%d", n, all)
      used[#used + 1] = Cables.NAMES[node.group] .. " " .. counts[#counts]
      same = same and counts[#counts] == counts[1]
    end
  end
  local text = T.title(g)
  if #used > 0 then text = text .. L", belegte Buchsen: " .. (same and #used > 1 and L"je " .. counts[1] or table.concat(used, ", ")) end
  local from = Net.sources(map.net, keys, Cables.NAMES, Cables.device_name, true)
  return text .. (#from > 0 and L". Kommt von: " .. table.concat(from, "; ") or "") .. "."
end

local function map_hint()
  if note and map.mode == "outage" then return note end   -- sonst verdeckt ihn der Text zum Gerät unter der Maus
  if map.hovered then
    local r = map.hovered.r
    return string.format(L"%d ausgewählt.  %s: %s, %s, %s, %s", #picked, r.name, r.model, r.work, group_name(r.group), r.power and L"An" or L"Aus")
  end
  if map.hovered_group and map.mode == "outage" and (map.hovered_group == map.out or map.out and map.hovered_group == map.out.parent) then return T.hint() end
  if map.hovered_group then return group_text(map.hovered_group) end
  if note then return note end
  if map.mode then return T.hint() end
  if map.focus then return group_text(map.focus) end
  if #picked == 1 and map.by_key[picked[1]] then return L"1 ausgewählt.  " .. rack_text(map.by_key[picked[1]]) end
  -- Warnungen zuerst: Was zu lang ist, wird hinten abgeschnitten.
  local parts = { #picked .. L" ausgewählt." }
  if search:find("%S") then parts[#parts + 1] = L"Suche aktiv: " .. search end
  if map.cables.guessed + map.cables.lost > 0 then parts[#parts + 1] = map.cables.guessed + map.cables.lost .. L" Leitungen ohne bekannten Weg." end
  if map.missing > 0 then parts[#parts + 1] = map.missing .. L" Geräte ohne Standort." end
  parts[#parts + 1] = L"Klick: Leitungen zeigen.   Strg / Shift + Klick: mehrere.   Mausrad: Zoom.   Ziehen: verschieben."
  return table.concat(parts, "  ")
end

-- Nummern und Farben nach einem Klick. Zeichnet nichts neu.
local function update_map()
  local s, place = DCT.ui.style(), {}
  for i, k in ipairs(picked) do place[k] = i end
  for _, b in ipairs(map.boxes) do
    local n = place[b.it.r.key]
    local look = n and PICKED or COLORS[b.it.r.kind]
    local fill = (n or b.active) and (b == map.box_hovered and b.active and look.hover or look.fill) or THING
    if fill ~= b.fill then b.fill = fill; b.box:SetBrushColor(fill) end
    b.label.set(n and tostring(n) or b.name, n and PICKED.text or (b.active and s.Text or s.TextMuted))
  end
  for _, g in ipairs(map.net.groups) do
    if g.rim then
      local color = map.on_way[g] and C.LIT or g.rim_color
      if color ~= g.rim_now then g.rim_now = color; g.rim:SetBrushColor(color) end
    end
  end
  local hint = map_hint()
  map.hint.set(T.cut(hint, LINE_LETTERS), s.TextSubtle)
  T.update_buttons()
  for _, b in ipairs(map.toggles) do
    local on = b.get()
    local text, color = b.name .. (on and L": an" or L": aus"), on and b.color or s.TextMuted
    if text ~= b.text then b.text = text; b.button.text:SetText(FText(text)) end
    if color ~= b.shown_color then
      b.shown_color = color
      b.button.text:SetColorAndOpacity({ SpecifiedColor = color, ColorUseRule = 0 })
    end
  end
  map.kind.set(KIND_FILTER[kind_filter], s.Text)
  map.group.set(GROUP_FILTER[group_filter], s.Text)
  if map.level_label then map.level_label.set(map.level .. L" von " .. map.levels, s.Text) end
end

-- Reihe für Reihe, so wie die Racks nebeneinander stehen: Liegen die Reihen auf der Karte quer, dann von links nach
-- rechts und von oben nach unten. Stehen sie senkrecht, dann von oben nach unten und von links nach rechts.
local function map_order()
  local list, upright = {}, 0
  for _, b in ipairs(map.boxes) do
    if b.active then
      list[#list + 1] = { key = b.it.r.key, p = b.place }
      -- Die Reihe läuft quer zur Tiefe des Racks, also in Richtung seiner Y-Achse.
      local t = math.rad(b.it.foot.yaw + 90)
      local du, dv = Map.to_map(map.shown_angle, math.cos(t), math.sin(t))
      upright = upright + (math.abs(dv) > math.abs(du) and 1 or -1)
    end
  end
  for _, x in ipairs(list) do
    if upright > 0 then x.across, x.along, x.deep = x.p.u, x.p.v, x.p.u2 - x.p.u1
    else x.across, x.along, x.deep = x.p.v, x.p.u, x.p.v2 - x.p.v1 end
  end
  table.sort(list, function(a, b)
    if a.across ~= b.across then return a.across < b.across end
    return a.key < b.key
  end)
  local rows, first = 0, nil
  for _, x in ipairs(list) do
    if not first or x.across - first.across > first.deep / 2 then rows, first = rows + 1, x end
    x.row = rows
  end
  table.sort(list, function(a, b)
    if a.row ~= b.row then return a.row < b.row end
    if a.along ~= b.along then return a.along < b.along end
    return a.key < b.key
  end)
  local out = {}
  for i, x in ipairs(list) do out[i] = x.key end
  return out
end

local paint_map              -- zeichnet den Inhalt der Karte, steht weiter unten
local paint_cables           -- legt die Leitungen auf die Karte
local paint_lit              -- lässt die Leitungen der angeklickten Geräte aufleuchten

local function map_pick(m, it, how)
  leave_search(map_menu)
  T.close_hits(m)
  if map.mode == "outage" then
    note, map.note_at = L"Klick einen Turm, eine Maschine oder einen Eintrag rechts an.", it
    update_map()
    return
  end
  choose(it.r.key, how, map_order())
  note, bulk, map.focus = nil, {}, nil
  paint_lit(m)
  update_map()
end

-- Klick auf einen Turm, eine Maschine oder einen Arbeitsplatz: zeigt nur die Leitungen, ausgewählt wird nichts.
local function focus_group(m, g)
  leave_search(map_menu)
  T.close_hits(m)
  if map.mode == "outage" then T.show_outage(m, g); return end
  clear_picked()
  note, map.focus = nil, map.focus ~= g and g or nil
  paint_lit(m)
  update_map()
end

-- Klick ins Leere: nichts leuchtet mehr. Eine Auswahl aus mehreren Geräten bleibt, damit keine Mühe verloren geht.
local function click_nowhere(m)
  leave_search(map_menu)
  T.close_hits(m)
  if map.mode == "outage" and map.out then T.show_outage(m, nil); return end
  if not map.focus and #picked ~= 1 then return end
  map.focus, note = nil, nil
  clear_picked()
  paint_lit(m)
  update_map()
end

-- Vergrößert oder verkleinert. Der Punkt x, y der Karte (Bildpunkte von ihrer Mitte aus) bleibt dabei stehen.
local function zoom_by(factor, x, y)
  local zoom = math.max(1, math.min(ZOOM_MAX, map.zoom * factor))
  if zoom < 1.001 then map.zoom, map.pan_u, map.pan_v = 1, 0, 0; return end
  local change = 1 / map.scale - 1 / (map.scale * zoom / map.zoom)
  map.pan_u, map.pan_v = map.pan_u + (x or 0) * change, map.pan_v + (y or 0) * change
  map.zoom = zoom
end

-- Wo die Maus steht, von der Mitte der Karte aus, auch außerhalb der Karte. nil, wenn das Spiel es nicht sagt.
local function mouse_place()
  local x, y = nil, nil
  try(function()
    local lib, pc = DCT.object("/Script/UMG.Default__WidgetLayoutLibrary"), DCT.player()
    if not (DCT.valid(lib) and DCT.valid(pc)) then return end
    local mouse, size, scale = lib:GetMousePositionOnViewport(pc), lib:GetViewportSize(pc), lib:GetViewportScale(pc)
    x = mouse.X - size.X / scale / 2 - FRAME_X - MAP_W / 2
    y = mouse.Y - size.Y / scale / 2 - FRAME_Y - MAP_H / 2
  end)
  if not (x and y) or x ~= x or y ~= y then return nil end
  return x, y
end

local function mouse_on_map()
  local x, y = mouse_place()
  if not x or math.abs(x) > MAP_W / 2 or math.abs(y) > MAP_H / 2 then return nil end
  return x, y
end

-- Das Mausrad: Die Karte liegt in einer Rolle, die sich kaum bewegt. Gibt die Rasten seit dem letzten Mal zurück,
-- nach vorn positiv.
local function wheel_turned()
  local at = map.wheel:GetScrollOffset()
  local moved = at - WHEEL_REST
  if math.abs(moved) < 0.3 then map.wheel_calm = map.wheel_calm + 1; return 0 end
  map.wheel:SetScrollOffset(WHEEL_REST)
  -- Beim Öffnen stellt das Spiel die Rolle erst ein. Auch ein Sprung bis an den Rand kommt nicht vom Mausrad.
  if map.wheel_calm < 3 or math.abs(moved) > WHEEL_REST - 0.3 then map.wheel_calm = 0; return 0 end
  if not map.wheel_seen then map.wheel_seen = true; DCT.log(L"Mausrad kommt an (%.2f)", moved) end
  local notches = math.max(1, math.min(4, math.floor(math.abs(moved) / WHEEL_NOTCH + 0.5)))
  return moved < 0 and notches or -notches
end

-- Ziehen: Beginnt, wenn die Maustaste auf einer leeren Stelle gedrückt wird. Bis zum Loslassen wird nur das fertige
-- Bild verschoben und erst danach neu gezeichnet.
local function start_drag(m)
  local v = map
  local x0, y0 = mouse_place()
  if not x0 or not v.limits then return end
  local dx, dy, moved = 0, 0, false
  v.dragging = true
  local function finish()
    v.pan_u, v.pan_v = v.pan_u - dx / v.scale, v.pan_v - dy / v.scale
    dx, dy = 0, 0
    paint_map(m)
    v.canvas:SetRenderTranslation({ X = 0, Y = 0 })
    update_map()
  end
  DCT.every(16, function()
    if map ~= v or not map_menu:is_open() or not DCT.valid(v.grab) then v.dragging = false; return true end
    if not v.grab:IsPressed() then
      v.dragging = false
      if moved then finish() else click_nowhere(m) end
      return true
    end
    local x, y = mouse_place()
    if not x then return end
    if not moved then
      if math.abs(x - x0) < DRAG_FROM and math.abs(y - y0) < DRAG_FROM then return end
      moved, note = true, nil
      if not v.drag_seen then v.drag_seen = true; DCT.log(L"Ziehen kommt an") end
    end
    -- Die Mitte des Bildes bleibt in der Halle, sonst ist die Karte irgendwann weg.
    local l = v.limits
    dx = math.max((l.cu - l.u2) * v.scale, math.min((l.cu - l.u1) * v.scale, x - x0))
    dy = math.max((l.cv - l.v2) * v.scale, math.min((l.cv - l.v1) * v.scale, y - y0))
    if math.abs(dx) > OVER or math.abs(dy) > OVER then
      x0, y0 = x0 + dx, y0 + dy
      finish()
    else
      v.canvas:SetRenderTranslation({ X = dx, Y = dy })
    end
  end)
end

-- Bedienung über der Karte. Sie bleibt beim Neuzeichnen stehen.
local function build_map_top(m)
  local s = DCT.ui.style()
  local before = {}
  for _, c in ipairs(m.controls) do before[c] = true end
  local function line_of(top)
    local line = new("HorizontalBox", m.tree)
    m.top:AddChildToVerticalBox(line):SetPadding(pad(0, top, 0, 0))
    return line
  end
  local function caption(line, text, left, color)
    put(line, DCT.ui.text(m.tree, text, s.SmallSize, color or s.TextSubtle, color and "SemiBold" or "Regular"), left)
  end
  local function redraw_after(fn) return function(d) fn(d); note = nil; paint_map(m); update_map() end end
  local function reset() map.zoom, map.pan_u, map.pan_v = 1, 0, 0 end

  local move = line_of(12)
  quiet_button(m, move, L"Drehen", 0, redraw_after(function() map_turn = (map_turn + 90) % 360; reset() end))
  map.toggles = {}
  local function toggle_button(name, left, width, color, get, flip)
    local c = m:button_at(function(w) put(move, fixed(m.tree, w, width), left) end, "", "Secondary", flip, s.ControlHeightSmall)
    c.fill = nil
    try(function() c.text.Font.Size = 13 end)        -- etwas kleiner, sonst stößt der Text an den Rand
    map.toggles[#map.toggles + 1] = { name = name, button = c, get = get, color = color }
  end
  for g = 1, #C.CABLE_TEXT do
    local name = Cables.NAMES[g]
    toggle_button(name, g == 1 and 20 or 4, ({ 124, 152, 154, 157, 165 })[g], C.CABLE_TEXT[g], function() return shown[g] end,
      function() shown[g] = not shown[g]; shown[C.HIGH], shown[C.MEDIUM] = shown[1], shown[1]; note = nil; paint_cables(m); paint_lit(m); update_map() end)
  end
  toggle_button(L"Verteiler", 20, 146, s.Text, function() return shown_towers end, redraw_after(function() shown_towers = not shown_towers end))
  toggle_button(L"Regale", 4, 126, C.SHELF_TEXT.floor, function() return shown_shelves end, redraw_after(function() shown_shelves = not shown_shelves end))

  local filters = line_of(8)
  caption(filters, L"Zeigen:  Art", 0)
  map.kind = selector(m, filters, 8, 110, redraw_after(function(d) kind_filter = step(kind_filter, d, #KIND_FILTER) end))
  caption(filters, L"Gruppe", 28)
  map.group = selector(m, filters, 8, 56, redraw_after(function(d) group_filter = step(group_filter, d, #GROUP_FILTER) end))
  if map.levels > 1 then
    caption(filters, L"Ebene", 28)
    map.level_label = selector(m, filters, 8, 70, redraw_after(function(d) map.level = step(map.level, d, map.levels); reset() end))
  end

  T.build_buttons(m, filters)

  local info = line_of(8)
  map.hint = label(m.tree, s.SmallSize, "Regular")
  put(info, map.hint.widget, 0, true)
  for _, c in ipairs(m.controls) do if not before[c] then m.keep[c] = true end end
end

-- Text und Schriftgröße für ein Kästchen: der Name, sonst seine letzten Ziffern, sonst nichts
local function fitting(name, width, height)
  local s = DCT.ui.style()
  local largest = math.max(8, math.floor(math.min(s.SmallSize, height * 0.6, width * 0.6)))
  for _, text in ipairs({ name, name:match("%d+$") or "" }) do
    for size = largest, 8, -1 do
      if (utf8.len(text) or #text) * size * LETTER + 3 <= width then return text, size end
    end
  end
  return "", largest
end

-- Eine Fläche für viele einfache Rechtecke. Beim Neuzeichnen werden die alten verschoben statt neu gebaut, das ist viel
-- schneller. set(list) nimmt { color, x, y, w, h, angle }, x und y sind die Mitte. step(seconds) arbeitet die Liste ab
-- und gibt true zurück, wenn alles liegt.
local function pool(m, canvas)
  local p = { canvas = canvas, items = {}, list = {}, at = 0, used = 0 }
  function p.set(list) p.list, p.at = list, 0 end
  function p.done() return p.at >= #p.list and p.used <= #p.list end
  function p.step(seconds)
    local stop = os.clock() + seconds
    while p.at < #p.list do
      p.at = p.at + 1
      local r, it = p.list[p.at], p.items[p.at]
      if not it then
        local b = new("Border", m.tree)
        b:SetVisibility(NO_MOUSE)
        it = { box = b, slot = canvas:AddChildToCanvas(b), on = true, angle = 0 }
        p.items[p.at] = it
      end
      if it.color ~= r[1] then it.color = r[1]; it.box:SetBrushColor(r[1]) end
      it.slot:SetPosition({ X = r[2] - r[4] / 2, Y = r[3] - r[5] / 2 })
      it.slot:SetSize({ X = r[4], Y = r[5] })
      local angle = r[6] and math.abs(r[6]) > 0.5 and r[6] or 0
      if angle ~= it.angle then it.angle = angle; it.box:SetRenderTransformAngle(angle) end
      if not it.on then it.on = true; it.box:SetVisibility(NO_MOUSE) end
      if p.at > p.used then p.used = p.at end
      if p.at % 16 == 0 and os.clock() > stop then return false end
    end
    while p.used > #p.list do                        -- was übrig ist, wird versteckt
      local it = p.items[p.used]
      it.on = false
      it.box:SetVisibility(COLLAPSED)
      p.used = p.used - 1
      if p.used % 16 == 0 and os.clock() > stop then return false end
    end
    return true
  end
  return p
end

-- Rahmen, Rolle für das Mausrad und die Flächen, auf die gezeichnet wird
local function build_frame(m)
  local s = DCT.ui.style()
  map.canvas, map.wheel, map.wheel_calm = new("CanvasPanel", m.tree), new("ScrollBox", m.tree), 0
  local inner = new("Border", m.tree)
  inner:SetBrushColor(CLEAR)
  inner:SetPadding(pad(0, WHEEL_REST, 0, WHEEL_REST))
  -- Unter der Karte liegt ein unsichtbarer Knopf. Er merkt, wenn die Maustaste auf einer leeren Stelle gedrückt ist.
  map.grab = new("Button", m.tree)
  map.grab:SetBackgroundColor(CLEAR)
  try(function() map.grab.IsFocusable = false end)
  map.canvas:SetVisibility(CHILDREN_ONLY)
  local function layer(mouse)
    local c = new("CanvasPanel", m.tree)
    c:SetVisibility(mouse)
    local slot = map.canvas:AddChildToCanvas(c)
    slot:SetPosition({ X = 0, Y = 0 })
    slot:SetSize({ X = MAP_W, Y = MAP_H })
    return c
  end
  map.ground, map.wires, map.lit = pool(m, layer(NO_MOUSE)), pool(m, layer(NO_MOUSE)), pool(m, layer(NO_MOUSE))
  map.front, map.marks = layer(CHILDREN_ONLY), layer(NO_MOUSE)
  -- Die Liste rechts liegt über allem und bleibt beim Ziehen stehen.
  map.side = new("CanvasPanel", m.tree)
  map.side:SetVisibility(CHILDREN_ONLY)
  local layers = new("Overlay", m.tree)
  for _, w in ipairs({ map.grab, map.canvas, map.side }) do
    local slot = layers:AddChildToOverlay(w)
    slot:SetHorizontalAlignment(FILL)
    slot:SetVerticalAlignment(FILL)
  end
  inner:SetContent(layers)
  local sheet = fixed(m.tree, inner, MAP_W)
  sheet:SetHeightOverride(MAP_H + 2 * WHEEL_REST)    -- etwas höher als der Rahmen, sonst rollt nichts
  map.wheel:AddChild(sheet)
  map.wheel:SetWheelScrollMultiplier(WHEEL_SPEED)
  map.wheel:SetAnimateWheelScrolling(false)
  map.wheel:SetAllowOverscroll(false)
  map.wheel:SetScrollBarVisibility(COLLAPSED)
  map.wheel:SetScrollOffset(WHEEL_REST)
  local frame = DCT.ui.box(m.tree, s.InputFill, s.InputOutline, s.SmallCornerRadius, 1, pad(0, 0, 0, 0))
  frame:SetClipping(CLIP)
  frame:SetContent(map.wheel)
  local size = fixed(m.tree, frame, MAP_W)
  size:SetHeightOverride(MAP_H)
  m.list:AddChild(size)
end

function paint_map(m)
  local s = DCT.ui.style()
  local canvas = map.front
  canvas:ClearChildren()
  -- Die alten Kästchen gibt es nicht mehr, also auch ihre Klicks nicht.
  local others = {}
  for _, c in ipairs(m.controls) do if not c.on_map then others[#others + 1] = c end end
  m.controls = others
  map.boxes, map.hovered, map.box_hovered, map.hovered_group = {}, nil, nil, nil
  local angle = (map.angle + map_turn) % 360
  map.shown_angle = angle
  local near = around(map.items, map.level)
  local hall = map.hall or near
  map.scale, map.limits, map.fit = 1, nil, nil
  for _, g in ipairs(map.net.groups) do g.rim, g.box = nil, nil end
  map.marks:ClearChildren()
  if not near then
    note = L"Hier steht kein Gerät."
    for _, p in ipairs({ map.ground, map.wires, map.lit }) do p.set({}); p.step(FIRST_WORK) end
    return
  end

  -- Ein Rechteck der Halle auf der Karte: links, oben, rechts, unten
  local function rect(h)
    local u1, v1 = Map.to_map(angle, h.x1, h.y1)
    local u2, v2 = Map.to_map(angle, h.x2, h.y2)
    return math.min(u1, u2), math.min(v1, v2), math.max(u1, u2), math.max(v1, v2)
  end
  local u1, v1, u2, v2 = rect(hall)
  local scale = math.min((MAP_W - 2 * MARGIN) / (u2 - u1), (MAP_H - 2 * MARGIN) / (v2 - v1)) * map.zoom
  local fit = { scale = scale, cu = (u1 + u2) / 2 + map.pan_u, cv = (v1 + v2) / 2 + map.pan_v, w = MAP_W, h = MAP_H }
  map.scale = scale

  local function at(widget, x, y, w, h)
    local slot = canvas:AddChildToCanvas(widget)
    slot:SetPosition({ X = x - w / 2, Y = y - h / 2 })
    slot:SetSize({ X = w, Y = h })
  end
  local function plain(color)
    local b = new("Border", m.tree)
    b:SetBrushColor(color)
    b:SetVisibility(NO_MOUSE)
    return b
  end

  -- Boden der Halle und das Raster, in dem das Spiel baut
  local a1, b1, a2, b2 = rect(hall)
  map.limits = { u1 = math.min(a1, fit.cu), v1 = math.min(b1, fit.cv), u2 = math.max(a2, fit.cu), v2 = math.max(b2, fit.cv), cu = fit.cu, cv = fit.cv }
  local x1, y1 = Map.to_px(fit, a1, b1)
  local x2, y2 = Map.to_px(fit, a2, b2)
  local ground = {}
  local function lay(color, x, y, w, h, a) ground[#ground + 1] = { color, x, y, w, h, a } end
  -- Der Rand der Halle sind vier Striche. Eine helle Fläche unter dem Boden würde beim Abdunkeln durchscheinen.
  lay(s.AccentBright, (x1 + x2) / 2, y1 - 1, x2 - x1 + 4, 2)
  lay(FLOOR, (x1 + x2) / 2, (y1 + y2) / 2, x2 - x1, y2 - y1)
  lay(s.AccentBright, (x1 + x2) / 2, y2 + 1, x2 - x1 + 4, 2)
  lay(s.AccentBright, x1 - 1, (y1 + y2) / 2, 2, y2 - y1)
  lay(s.AccentBright, x2 + 1, (y1 + y2) / 2, 2, y2 - y1)
  local line = GRID * scale >= CELL_SMALL and LINE or LINE_FAR
  local left, right, top, bottom = math.max(x1, -OVER), math.min(x2, MAP_W + OVER), math.max(y1, -OVER), math.min(y2, MAP_H + OVER)
  if right > left and bottom > top then
    for i = math.ceil(a1 / GRID), math.floor(a2 / GRID) do
      local x = Map.to_px(fit, i * GRID, 0)
      if x > left and x < right then lay(line, x, (top + bottom) / 2, 1, bottom - top) end
    end
    for i = math.ceil(b1 / GRID), math.floor(b2 / GRID) do
      local _, y = Map.to_px(fit, 0, i * GRID)
      if y > top and y < bottom then lay(line, (left + right) / 2, y, right - left, 1) end
    end
  end

  -- Platz auf der Karte, oder nil, wenn es nicht im Bild ist
  local function spot(foot)
    local p = Map.place(angle, foot)
    local x, y = Map.to_px(fit, p.u, p.v)
    local w, h = p.w * scale, p.h * scale
    local reach = math.max(w, h) / 2
    if x + reach < -OVER or y + reach < -OVER or x - reach > MAP_W + OVER or y - reach > MAP_H + OVER then return nil end
    return p, x, y, math.max(w, 2), math.max(h, 2)
  end

  -- Regale zuerst, darüber Wände und alles andere. Was an einer Leitung hängt, wird weiter unten gezeichnet.
  local named = {}
  for _, what in ipairs({ "shelf", "wall", "thing" }) do
    for _, t in ipairs(map.things) do
      if t.level == map.level and (t.what or "thing") == what and (what ~= "shelf" or shown_shelves) and not map.net.at[t.key or ""] then
        local p, x, y, w, h = spot(t.foot)
        if p then
          local gap = what ~= "thing" and math.min(w, h) >= 4 and 1 or 0   -- eine feine Fuge, damit man die Teile zählen kann
          lay(t.color or C.TASK.other[2], x, y, w - gap, h - gap, p.a)
          if what == "thing" and t.title then named[#named + 1] = { t.title, x, y, w, h } end
        end
      end
    end
  end
  map.ground.set(ground)
  map.fit = fit
  paint_cables(m)
  paint_lit(m)
  local budget = os.clock() + FIRST_WORK
  for _, p in ipairs({ map.ground, map.wires, map.lit }) do p.step(math.max(0, budget - os.clock())) end

  -- Ein Name mitten in einer Fläche, wenn er hineinpasst
  local function write(name, x, y, w, h)
    local text, size = fitting(name, w, h)
    if text ~= name then return end
    local l = label(m.tree, size, "SemiBold")
    l.set(text, s.Text)
    local plate = DCT.ui.box(m.tree, CLEAR, CLEAR, 0, 0, pad(0, 0, 0, 0))
    plate:SetVisibility(NO_MOUSE)
    plate:SetHorizontalAlignment(CENTER)
    plate:SetVerticalAlignment(CENTER)
    plate:SetContent(l.widget)
    at(plate, x, y, w, h)
  end
  for _, n in ipairs(named) do write(table.unpack(n)) end

  -- Türme, Maschinen und Arbeitsplätze
  for _, g in ipairs(map.net.groups) do
    local p, x, y, w, h
    if g.level == map.level and g.foot and (g.look ~= "tower" or shown_towers) then p, x, y, w, h = spot(g.foot) end
    if p then
      local task = C.TASK[g.task or "other"]
      local fill, edge, wide = task[2], task[1], g.task == "other" and 1 or 2
      if g.look == "tower" then
        edge = g.color and C.TOWER[(g.color - 1) % #C.TOWER + 1] or C.RIM
        wide = math.max(2, math.min(5, 5 * scale))
        w, h = math.max(w, 8), math.max(h, 6)
      end
      g.rim_color, g.rim_now = edge, edge
      -- Der Rand ist ein eigenes Kästchen, damit er aufleuchten kann, ohne dass neu gezeichnet wird.
      g.rim = new("Border", m.tree)
      g.rim:SetBrushColor(edge)
      g.rim:SetVisibility(VISIBLE)
      if math.abs(p.a) > 0.5 then g.rim:SetRenderTransformAngle(p.a) end
      at(g.rim, x, y, w + 2 * wide, h + 2 * wide)
      m.controls[#m.controls + 1] = { box = g.rim, fn = function() focus_group(m, g) end, pick = function() focus_group(m, g) end, on_map = true }
      local t, long = math.rad(p.a), w >= h
      local function inside(color, i, n)             -- das i-te von n Teilen, an der langen Seite entlang
        local part = (long and w or h) / n
        local away = (i - (n + 1) / 2) * part
        local ax, ay = long and away or 0, long and 0 or away
        local b = plain(color)
        if math.abs(p.a) > 0.5 then b:SetRenderTransformAngle(p.a) end
        at(b, x + ax * math.cos(t) - ay * math.sin(t), y + ax * math.sin(t) + ay * math.cos(t),
          math.max(1, long and part - (n > 1 and 1 or 0) or w), math.max(1, long and h or part - (n > 1 and 1 or 0)))
      end
      if g.look == "tower" then
        for i, node in ipairs(g.nodes) do inside(C.CABLE[node.group or 0] or C.RIM, i, #g.nodes) end
      else
        inside(fill, 1, 1)
        if g.label then write(g.label, x, y, w, h) end
      end
    end
  end

  for _, it in ipairs(map.items) do
    local p, x, y, w, h
    if it.level == map.level then p, x, y, w, h = spot(it.foot) end
    if p then
      w, h = math.max(w - 1, 3), math.max(h - 1, 3)     -- eine feine Fuge zwischen den Nachbarn
      local name, text_size = fitting(it.r.name, w, h)
      local b = { it = it, active = visible(it.r), place = p, name = name }
      b.fill = b.active and COLORS[it.r.kind].fill or THING
      -- Racks haben denselben Rand wie der Turm, an dem sie hängen.
      local tower = Net.tower_of(map.net, it.r.key)
      local edge = tower and C.TOWER[(tower.color - 1) % #C.TOWER + 1] or s.InputOutline
      b.box = DCT.ui.box(m.tree, b.fill, edge, math.min(3, w / 5, h / 5), tower and math.max(1, math.min(4, math.floor(5 * scale + 0.5))) or 1, pad(0, 0, 0, 0))
      b.box:SetClipping(CLIP)
      b.box:SetVisibility(VISIBLE)
      b.box:SetHorizontalAlignment(CENTER)
      b.box:SetVerticalAlignment(CENTER)
      if math.abs(p.a) > 0.5 then b.box:SetRenderTransformAngle(p.a) end
      b.label = label(m.tree, text_size, "SemiBold")
      b.box:SetContent(b.label.widget)
      at(b.box, x, y, w, h)
      map.boxes[#map.boxes + 1] = b
      local function pick_it(how) if b.active then map_pick(m, it, how) end end
      m.controls[#m.controls + 1] = { box = b.box, fn = function() pick_it() end, pick = pick_it, on_map = true }
      -- Querstrich unten im Kästchen in der Farbe der Gruppe
      local color = b.active and GROUP_COLORS[it.r.group]
      if color then
        local high = math.max(2, math.floor(h * 0.18 + 0.5))
        local away, t = h / 2 - high / 2 - 1, math.rad(p.a)
        local stripe = plain(color)
        if math.abs(p.a) > 0.5 then stripe:SetRenderTransformAngle(p.a) end
        at(stripe, x - away * math.sin(t), y + away * math.cos(t), math.max(w - 2, 2), high)
      end
    end
  end

  -- Dein Standort: ein Punkt und ein Strich in Blickrichtung
  local me = map.player
  if me then
    local x, y = Map.to_px(fit, Map.to_map(angle, me.x, me.y))
    if x >= -OVER and y >= -OVER and x <= MAP_W + OVER and y <= MAP_H + OVER then
      local t = math.rad(me.yaw)
      local du, dv = Map.to_map(angle, math.cos(t), math.sin(t))
      local nose = DCT.ui.box(m.tree, s.Text, s.Text, 1, 0, pad(0, 0, 0, 0))
      nose:SetVisibility(NO_MOUSE)
      nose:SetRenderTransformAngle(math.deg(math.atan(dv, du)))
      at(nose, x + du * 9, y + dv * 9, 18, 3)
      local dot = DCT.ui.box(m.tree, s.Text, s.Text, 6, 0, pad(0, 0, 0, 0))
      dot:SetVisibility(NO_MOUSE)
      at(dot, x, y, 12, 12)
      local text = DCT.ui.text(m.tree, L"Du", s.SmallSize, s.Text, "SemiBold")
      text:SetVisibility(NO_MOUSE)
      at(text, x + 24, y, 26, 20)
    end
  end
  T.paint_marks(m)
end

-- Zeichnet, was die Werkzeuge hervorheben: Kästchen, Nummern und den Rahmen um einen Treffer. Alles liegt über der
-- Karte und nimmt keine Klicks an.
function T.paint_marks(m)
  map.marks:ClearChildren()
  map.ring = nil
  local list, dark = {}, 1
  if map.mode == "problems" then
    dark = C.DARK
    for i, p in ipairs(map.problems) do
      local x = p.key and map.foot[p.key] or p.group and map.foot[p.group]
      if x then list[#list + 1] = { x, C.ALARM[p.level], tostring(i), p.group ~= nil } end
    end
  elseif map.mode == "outage" and map.out then
    dark = C.DARK
    for key in pairs(map.summary.less) do if map.by_key[key] and map.foot[key] then list[#list + 1] = { map.foot[key], C.ALARM[Tools.SLOW] } end end
    for key, missing in pairs(map.summary.lost) do
      if map.by_key[key] and map.foot[key] then list[#list + 1] = { map.foot[key], C.lost(Tools.worst(missing)), nil, false, missing } end
    end
    for _, x in ipairs(map.summary.groups) do list[#list + 1] = { map.foot[x.group], C.lost(Tools.worst(x.lost)), nil, false, x.lost } end
    list[#list + 1] = { map.foot[map.out], { C.LIT, C.ALARM[Tools.BAD][1] }, "X" }
  end
  if dark ~= map.dark then
    map.dark = dark
    map.front:SetRenderOpacity(dark)
    map.ground.canvas:SetRenderOpacity(dark)
  end
  if not map.fit then return end
  local s, scale = DCT.ui.style(), map.fit.scale
  local function at(widget, x, y, w, h, a)
    widget:SetVisibility(NO_MOUSE)
    if a and math.abs(a) > 0.5 then widget:SetRenderTransformAngle(a) end
    local slot = map.marks:AddChildToCanvas(widget)
    slot:SetPosition({ X = x - w / 2, Y = y - h / 2 })
    slot:SetSize({ X = w, Y = h })
  end
  local function place(foot)
    local p = Map.place(map.shown_angle, foot)
    local x, y = Map.to_px(map.fit, p.u, p.v)
    local w, h = math.max(p.w * scale, 6), math.max(p.h * scale, 6)
    if x + w < -OVER or y + h < -OVER or x - w > MAP_W + OVER or y - h > MAP_H + OVER then return nil end
    return x, y, w, h, p.a
  end
  local badges = {}
  for _, e in ipairs(list) do
    local x, y, w, h, a = nil, nil, nil, nil, nil
    if e[1].level == map.level then x, y, w, h, a = place(e[1].foot) end
    if x then
      local wide = math.max(2, math.min(4, 4 * scale))
      if e[4] then                                   -- ein Turm mit Hinweis behält seine Farben und bekommt nur einen Rahmen
        at(DCT.ui.box(m.tree, CLEAR, e[2][1], 3, wide + 1, pad(0, 0, 0, 0)), x, y, w + 4 * wide, h + 4 * wide, a)
      else
        local b = DCT.ui.box(m.tree, e[2][2], e[2][1], math.min(3, w / 5, h / 5), wide, pad(0, 0, 0, 0))
        b:SetHorizontalAlignment(CENTER)
        b:SetVerticalAlignment(CENTER)
        local text, size = fitting(e[1].name or "", w, h)
        if e[3] == "X" then text, size = "X", math.max(9, math.min(18, math.floor(h * 0.6))) end
        b:SetContent(DCT.ui.text(m.tree, text, size, s.Text, "SemiBold"))
        at(b, x, y, w, h, a)
        -- Unten ein Streifen je Sorte, die fehlt. So sieht man auch, wenn es mehrere sind.
        local kinds = {}
        for _, g in ipairs(Tools.ORDER) do if e[5] and e[5][g] then kinds[#kinds + 1] = g end end
        if #kinds > 1 and math.abs(a) <= 0.5 then
          local high, part = math.max(3, math.min(10, math.floor(h * 0.16))), (w - 2 * wide) / #kinds
          for i, g in ipairs(kinds) do
            local bar = new("Border", m.tree)
            bar:SetBrushColor(C.CABLE[g])
            at(bar, x - w / 2 + wide + (i - 0.5) * part, y + h / 2 - wide - high / 2, math.max(1, part), high)
          end
        end
      end
      if e[3] and e[3] ~= "X" then badges[#badges + 1] = { e[3], e[2][1], x, y - h / 2 - 11 } end
    end
  end
  for _, b in ipairs(badges) do at(T.badge(m, b[1], b[2]), b[3], b[4], 22, 22) end
  if map.mark and map.mark.level == map.level then
    local x, y, w, h, a = place(map.mark.foot)
    if x then
      map.ring = DCT.ui.box(m.tree, CLEAR, C.LIT, 6, 4, pad(0, 0, 0, 0))
      at(map.ring, x, y, w + 18, h + 18, a)
    end
  end
end

function T.badge(m, text, color)
  local b = DCT.ui.box(m.tree, color, C.LIT, 11, 1, pad(0, 0, 0, 0))
  b:SetHorizontalAlignment(CENTER)
  b:SetVerticalAlignment(CENTER)
  b:SetContent(DCT.ui.text(m.tree, text, 11, PICKED.text, "SemiBold"))
  return b
end

-- Holt eine Stelle in die Mitte, vergrößert, wenn man weit weg ist, und lässt sie kurz blinken.
function T.jump(m, target)
  if not target or not map.fit then return end
  map.level = target.level
  local p = Map.place(map.shown_angle, target.foot)
  local base, cu, cv = map.scale / map.zoom, map.fit.cu - map.pan_u, map.fit.cv - map.pan_v
  map.zoom = math.max(map.zoom, math.min(ZOOM_MAX, math.max(1, 0.8 / base)))
  local aside = map.side_open and (T.W / 2) / (base * map.zoom) or 0     -- nicht unter die Liste
  map.pan_u, map.pan_v = p.u - cu + aside, p.v - cv
  map.mark = target
  paint_map(m)
  local v, left = map, 8
  DCT.every(220, function()
    if map ~= v or not map_menu:is_open() or v.mark ~= target then return true end
    left = left - 1
    if left <= 0 then
      v.mark = nil
      if v.ring then v.ring:SetVisibility(COLLAPSED) end
      return true
    end
    if v.ring then v.ring:SetVisibility(left % 2 == 0 and NO_MOUSE or COLLAPSED) end
  end)
end

-- Die Liste rechts in der Karte. sections: { name, color, rows }, rows: { number, color, title, detail, fn }. Ein Klick
-- auf eine Überschrift klappt sie zu. Ist die Liste länger als die Karte, scrollt sie. sections = nil schließt sie.
function T.side(m, title, detail, sections, keep)
  local offset = keep and map.side_list and try(function() return map.side_list:GetScrollOffset() end) or 0
  local others = {}
  for _, c in ipairs(m.controls) do if not c.on_side then others[#others + 1] = c end end
  m.controls = others
  map.side:ClearChildren()
  map.side_open, map.side_back, map.side_list = sections ~= nil, nil, nil
  if not sections then return end
  local s = DCT.ui.style()
  map.folded = map.folded or {}
  local column, list, high = new("VerticalBox", m.tree), new("ScrollBox", m.tree), 0
  local name = DCT.ui.text(m.tree, T.cut(title, sections.back and 28 or 34), s.SmallSize, s.Text, "SemiBold")
  if sections.back then                              -- "Zurück" steht fest über der Liste und scrollt nicht weg
    local top = new("HorizontalBox", m.tree)
    put(top, name, 0, true)
    local b = DCT.ui.box(m.tree, s.InputFill, s.InputOutline, 4, 1, pad(8, 0, 8, 0))
    b:SetVisibility(VISIBLE)
    b:SetContent(DCT.ui.text(m.tree, L"Zurück", 11, s.Text, "SemiBold"))
    put(top, b, 8)
    m.controls[#m.controls + 1] = { box = b, fn = sections.back, fill = s.InputFill, hover = C.TASK.other[2], on_side = true }
    column:AddChildToVerticalBox(top)
  else
    column:AddChildToVerticalBox(name)
  end
  column:AddChildToVerticalBox(DCT.ui.text(m.tree, T.cut(detail, 44), 11, s.TextMuted, "Regular"))
  list:SetAnimateWheelScrolling(false)
  list:SetAllowOverscroll(false)
  list:SetConsumeMouseWheel(1)                       -- EConsumeMouseWheel::Always: Das Rad geht nie an die Karte weiter
  local function add(widget, height)
    local size = fixed(m.tree, widget, T.W - 34)
    size:SetHeightOverride(height - 4)
    local gap = new("Border", m.tree)
    gap:SetBrushColor(CLEAR)
    gap:SetPadding(pad(0, 2, 0, 2))
    gap:SetContent(size)
    list:AddChild(gap)
    high = high + height
  end
  local function card(content, fn, fill)
    local c = DCT.ui.box(m.tree, fill, s.InputOutline, 4, fn and 1 or 0, pad(10, 2, 8, 2))
    c:SetVerticalAlignment(CENTER)
    c:SetVisibility(VISIBLE)
    c:SetContent(content)
    if fn then m.controls[#m.controls + 1] = { box = c, fn = fn, fill = fill, hover = C.TASK.other[2], on_side = true } end
    return c
  end
  for _, part in ipairs(sections) do
    local name, color, rows = part[1], part[2], part[3]
    local shut = map.folded[name] == true
    if name ~= "" then
      local head = new("HorizontalBox", m.tree)
      local spot = fixed(m.tree, DCT.ui.box(m.tree, color or C.RIM, color or C.RIM, 3, 0, pad(0, 0, 0, 0)), 12)
      spot:SetHeightOverride(12)
      put(head, spot, 0)
      put(head, DCT.ui.text(m.tree, T.cut(name, 30), 13, color or s.Text, "SemiBold"), 8, true)
      put(head, DCT.ui.text(m.tree, (part.count or #rows) .. (shut and "  +" or "  -"), 13, s.TextMuted, "SemiBold"), 8)
      add(card(head, function() map.folded[name] = not shut; T.side(m, title, detail, sections, true) end, CLEAR), T.HEAD)
    end
    for i = 1, shut and 0 or math.min(#rows, T.MOST) do
      local r = rows[i]
      local line, texts = new("HorizontalBox", m.tree), new("VerticalBox", m.tree)
      if r[1] then
        local spot = fixed(m.tree, T.badge(m, r[1], r[2]), 22)
        spot:SetHeightOverride(22)
        put(line, spot, 0)
      end
      texts:AddChildToVerticalBox(DCT.ui.text(m.tree, T.cut(r[3], r[1] and 31 or 35), 13, s.Text, "SemiBold"))
      texts:AddChildToVerticalBox(DCT.ui.text(m.tree, T.cut(r[4] or "", r[1] and 34 or 38), 11, s.TextMuted, "Regular"))
      put(line, texts, r[1] and 10 or 0, true)
      add(card(line, r[5], s.InputFill), T.ROW)
    end
    if not shut and #rows > T.MOST then
      add(DCT.ui.text(m.tree, L"... und " .. #rows - T.MOST .. L" weitere", 11, s.TextMuted, "Regular"), T.HEAD)
    end
  end
  local tall = math.min(high, MAP_H - 16 - 58)
  local window = fixed(m.tree, list, T.W - 20)
  window:SetHeightOverride(math.max(tall, 1))
  column:AddChildToVerticalBox(window):SetPadding(pad(0, 4, 0, 0))
  local p = s.panels[1] or { fill = s.InputFill, outline = s.InputOutline }
  local back = DCT.ui.box(m.tree, { R = p.fill.R, G = p.fill.G, B = p.fill.B, A = 0.97 }, s.InputOutline, s.SmallCornerRadius, 1, pad(10, 8, 10, 8))
  back:SetVisibility(VISIBLE)                        -- Klicks auf die Liste gehen nicht auf die Karte darunter
  back:SetContent(column)
  local slot = map.side:AddChildToCanvas(back)
  slot:SetPosition({ X = MAP_W - T.W - 8, Y = 8 })
  slot:SetSize({ X = T.W, Y = 58 + tall })
  map.side_back, map.side_list = back, list
  if offset > 0 then list:SetScrollOffset(offset) end
end

-- Verteilt Einträge auf Abteilungen. of(x) gibt { Rang, Name, Farbe } zurück. Die Reihenfolge darin bleibt.
function T.sections(entries, of, row)
  local by, out = {}, {}
  for i, x in ipairs(entries) do
    local place = of(x)
    local part = by[place[2]]
    if not part then
      part = { place[2], place[3], {}, rank = place[1], first = i }
      by[place[2]] = part
      out[#out + 1] = part
    end
    table.insert(part[3], row(x, i))
  end
  table.sort(out, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    return a.first < b.first
  end)
  return out
end

-- Fehlersuche --------------------------------------------------------------------------------------

function T.read_problems(again)
  for _, r in ipairs(again and map.everything or {}) do   -- der Zustand kann sich seit dem Öffnen geändert haben
    local info = DCT.valid(r.rack) and DCT.rack(r.rack)
    if info then
      r.status = tostring(info.status or L"unbekannt")
      r.state, r.power = STATUS[info.status] or r.status, info.on == true
    end
  end
  map.problems = Tools.problems(map.everything, map.net, Cables.NAMES, T.title, Cables.outlet_count)
  map.serious, map.hints = 0, 0
  for _, p in ipairs(map.problems) do
    if p.level == Tools.HINT then map.hints = map.hints + 1 else map.serious = map.serious + 1 end
  end
end

-- Eine Abteilung mit ihrer Farbe: { Rang, Name, Farbe }
function T.place(p)
  return { p[1], p[2], p == Tools.ERRORS and C.ALARM[Tools.BAD][1] or p[3] and C.lost(p[3])[1] or DCT.ui.style().Text }
end

-- Zeile zu einem Problem. Ein Klick springt hin.
function T.problem_row(m, p, i)
  return { i and tostring(i), C.ALARM[p.level][1], p.title, p.detail, function()
    note = p.title .. ". " .. (p.detail or "")
    if p.key then picked, anchor, map.focus = { p.key }, p.key, nil else clear_picked(); map.focus = p.group end
    T.jump(m, p.key and map.foot[p.key] or map.foot[p.group])
    update_map()
  end }
end

-- Die Abteilung "Fehler". Sie steht immer oben, auch wenn es keine gibt.
function T.errors(m, numbered)
  local rows = {}
  for i, p in ipairs(map.problems) do if p.level ~= Tools.HINT then rows[#rows + 1] = T.problem_row(m, p, numbered and i) end end
  local place = T.place(Tools.ERRORS)
  if #rows == 0 then return { place[2], DCT.ui.style().Success, { { nil, nil, L"Keine Fehler", L"alle Geräte laufen" } }, count = 0 } end
  return { place[2], place[3], rows }
end

function T.show_problems(m)
  local hints = {}
  for i, p in ipairs(map.problems) do if p.level == Tools.HINT then hints[#hints + 1] = { p, i } end end
  local parts = T.sections(hints, function(h)
    return T.place(h[1].key and Tools.RACKS or Tools.section(h[1].group))
  end, function(h) return T.problem_row(m, h[1], h[2]) end)
  table.insert(parts, 1, T.errors(m, true))
  T.side(m, L"Probleme: " .. map.serious, map.hints .. L" Hinweise. Klick springt hin", parts)
end

-- Ausfall-Vorschau ---------------------------------------------------------------------------------

-- "Strom, Netzwerk": die Namen der Sorten in fester Reihenfolge. of: Sorte -> irgendwas
function T.kinds_text(of)
  local out = {}
  for _, g in ipairs(Tools.ORDER) do if of[g] then out[#out + 1] = Cables.NAMES[g] end end
  return table.concat(out, ", ")
end

-- Was bewirkt ein Ausfall? Eine kurze Zeile dazu
function T.effect(x)
  if x.hit > 0 then return x.hit .. L" Racks: kein " .. T.kinds_text(x.racks) end
  if x.weak > 0 then return x.weak .. L" Racks bekommen weniger" end
  if x.devices > 0 then return x.devices == 1 and L"trifft ein anderes Gerät" or L"trifft " .. x.devices .. L" andere Geräte" end
  return L"trifft niemanden"
end

-- Zeigt, was ohne diese Gruppe ausfällt. g = nil zeigt alle Geräte nach Abteilungen, die wichtigsten zuerst.
function T.show_outage(m, g)
  note, map.focus, map.out = nil, nil, g
  clear_picked()
  if not g then
    map.summary = nil
    map.weakest = map.weakest or Tools.weakest(map.net)
    local parts = T.sections(map.weakest, function(w) return T.place(w.place) end, function(w)
      return { nil, nil, w.title, T.effect(w.summary), function() T.show_outage(m, w.group) end }
    end)
    table.insert(parts, 1, T.errors(m))
    T.side(m, L"Was passiert, wenn ...", L"Klick einen Eintrag an oder einen Turm", parts)
  else
    local x = Tools.summary(map.net, g)
    map.summary = x
    -- Fehler: was in diesem Fall fehlt, je Sorte eine Zeile
    local missing = {}
    for _, kind in ipairs(Tools.ORDER) do
      local racks, others = #(x.racks[kind] or {}), #(x.others[kind] or {})
      if racks + others > 0 then
        missing[#missing + 1] = { nil, nil, Cables.NAMES[kind] .. L" fehlt",
          racks > 0 and racks .. L" Racks" .. (others > 0 and L" und " .. others .. L" andere Geräte" or "") or others == 1 and L"bei einem Gerät" or L"bei " .. others .. L" Geräten" }
      end
    end
    if x.weak > 0 then missing[#missing + 1] = { nil, nil, x.weak .. L" Racks bekommen weniger", L"ein Teil kommt von anderen Geräten" } end
    if #missing == 0 then missing[1] = { nil, nil, L"Keine Folgen", L"daran hängt nichts" } end
    -- Betroffene Geräte: gleiche mit gleichem Schaden in einer Zeile
    local by, list = {}, {}
    local function add(name, lost, place, target)
      local id = name .. "|" .. T.kinds_text(lost)
      if not by[id] then by[id] = { name = name, lost = lost, place = place, targets = {} }; list[#list + 1] = by[id] end
      table.insert(by[id].targets, target)
    end
    local keys = {}
    for key in pairs(x.lost) do if map.by_key[key] then keys[#keys + 1] = key end end
    table.sort(keys)
    for _, key in ipairs(keys) do
      local tower = Net.tower_of(map.net, key)
      add(tower and Net.short(T.title(tower)) or L"Racks ohne Turm", x.lost[key], Tools.RACKS, map.foot[tower or key])
    end
    for _, o in ipairs(x.groups) do
      if o.group.look == "tower" then                -- jeder Verteiler für sich, dahin, wo er hingehört
        for _, u in ipairs(map.net.units) do
          if u.parent == o.group and x.lost[u.nodes[1].key] then add(u.base, x.lost[u.nodes[1].key], Tools.section(u), map.foot[u]) end
        end
      else
        add(o.group.base or T.title(o.group), o.lost, Tools.section(o.group), map.foot[o.group])
      end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    local parts = T.sections(list, function(e) return T.place(e.place) end, function(e)
      local n, turn = #e.targets, 0
      local title = e.place == Tools.RACKS and n .. L" Racks: " .. e.name or n > 1 and n .. "x " .. e.name or e.name
      return { nil, nil, title, L"kein " .. T.kinds_text(e.lost), function()
        turn = e.place == Tools.RACKS and 1 or turn % n + 1   -- bei mehreren gleichen zeigt jeder Klick das nächste
        T.jump(m, e.targets[turn])
        update_map()
      end }
    end)
    local place = T.place(Tools.ERRORS)
    table.insert(parts, 1, { place[2], place[3], missing })
    parts.back = function() T.show_outage(m, nil) end
    T.side(m, T.title(g), L"fällt aus: " .. x.hit .. L" von " .. x.all .. L" Racks betroffen", parts)
  end
  paint_lit(m)
  T.paint_marks(m)
  update_map()
end

function T.hint()
  if map.mode == "problems" then
    if #map.problems == 0 then return L"Keine Probleme gefunden." end
    return string.format(L"%d Geräte laufen nicht richtig, dazu %d Hinweise. Klick auf einen Eintrag springt hin.", map.serious, map.hints)
  end
  if not map.out then return L"Nur eine Vorschau, im Spiel passiert nichts. Klick einen Turm oder eine Maschine an." end
  local x = map.summary
  local parts = {}
  for _, g in ipairs(Tools.ORDER) do if x.racks[g] then parts[#parts + 1] = #x.racks[g] .. L" kein " .. Cables.NAMES[g] end end
  return string.format(L"Fällt aus: %s. Racks: %s. Dazu %d %s.", T.title(map.out), #parts > 0 and table.concat(parts, ", ") or L"keins betroffen", x.devices, x.devices == 1 and L"anderes Gerät" or L"andere Geräte")
end

-- Schaltet ein Werkzeug ein, um oder aus.
function T.switch(m, mode)
  leave_search(map_menu)
  note, map.out, map.summary, map.focus, map.hits = nil, nil, nil, nil, nil
  clear_picked()
  map.mode = map.mode ~= mode and mode or nil
  if map.mode == "outage" then T.show_outage(m, nil); return end
  if map.mode == "problems" then T.read_problems(true); T.show_problems(m) else T.side(m, nil) end
  paint_lit(m)
  T.paint_marks(m)
  update_map()
end

-- Suche --------------------------------------------------------------------------------------------

function T.close_hits(m)
  if not map.hits then return end
  map.hits = nil
  if map.mode == "problems" then T.show_problems(m) elseif map.mode == "outage" then T.show_outage(m, map.out) else T.side(m, nil) end
end

function T.search(m, text)
  if not text:find("%S") then T.close_hits(m); return end
  local hits = Tools.find(text, map.everything, map.net, T.title, function(g)
    local names = {}
    for _, node in ipairs(g.nodes) do
      names[#names + 1] = map.titles[node.class]
      names[#names + 1] = Cables.device_name(node)
    end
    return names
  end)
  map.hits = hits
  local rows = {}
  for i, x in ipairs(hits) do
    local turn = 0
    rows[i] = { nil, nil, x.title, x.detail, function()
      note, map.mode, map.out, map.summary = nil, nil, nil, nil
      if x.key then
        picked, anchor, map.focus = { x.key }, x.key, nil
        map.hits = nil
        T.side(m, nil)
        T.jump(m, map.foot[x.key])
      else
        turn = turn % #x.groups + 1                  -- bei mehreren gleichen zeigt jeder Klick das nächste
        clear_picked()
        map.focus = x.groups[turn]
        if #x.groups == 1 then map.hits = nil; T.side(m, nil) end
        T.jump(m, map.foot[map.focus])
      end
      leave_search(map_menu)
      update_map()
    end }
  end
  if #rows == 0 then
    T.side(m, L"Nichts gefunden", L"Such nach einem Namen, z. B. C24", { { "", nil, {} } })
    return
  end
  T.side(m, L"Treffer: " .. #hits, L"Klick auf einen Treffer springt hin", T.sections(hits, function(x)
    if x.key then return T.place(Tools.RACKS) end
    return T.place(Tools.section(x.groups[1]))
  end, function(_, i) return rows[i] end))
end

-- Knöpfe und Suchfeld rechts neben den Filtern
function T.build_buttons(m, line)
  local s = DCT.ui.style()
  local function tool(name, left, width, mode)
    local c = m:button_at(function(w) put(line, fixed(m.tree, w, width), left) end, name, "Secondary", function() T.switch(m, mode) end, s.ControlHeightSmall)
    c.fill = nil
    return { button = c, mode = mode, text = name }
  end
  map.tools = { tool(L"Probleme", 20, 150, "problems"), tool(L"Ausfall", 8, 100, "outage") }
  -- Das Eingabefeld des ModKits setzt sich sonst in eine eigene Zeile. Hier kommt es in die Zeile der Filter.
  local top = m.top
  m.top = { AddChildToVerticalBox = function(_, w)
    w:SetHeightOverride(s.ControlHeightSmall)
    put(line, fixed(m.tree, w, map.levels > 1 and 130 or 285), 14)
    return { SetPadding = function() end }
  end }
  local ok, err = pcall(function() m:input(L"Suchen, z. B. C24", function(text) T.search(m, text) end, "") end)
  m.top = top
  if not ok then DCT.warn(L"Suchfeld der Karte geht nicht: %s", tostring(err)) end
end

function T.update_buttons()
  local s = DCT.ui.style()
  for _, b in ipairs(map.tools) do
    local on = map.mode == b.mode
    local text = b.mode == "problems" and L"Probleme: " .. map.serious or b.text
    if text ~= b.text then b.text = text; b.button.text:SetText(FText(text)) end
    if on ~= b.on then b.on = on; b.button.box:SetBrushColor(on and C.ALARM[Tools.BAD][2] or s.InputFill) end
    local color = b.mode == "problems" and (map.serious > 0 and C.ALARM[Tools.BAD][1] or s.Success) or s.Text
    if on then color = s.Text end
    if color ~= b.color then
      b.color = color
      b.button.text:SetColorAndOpacity({ SpecifiedColor = color, ColorUseRule = 0 })
    end
  end
end

-- Die Ebene, zu der eine Höhe gehört
local function level_of(z)
  local level = 1
  for i, floor in ipairs(map.floors) do if z >= floor - LEVEL_GAP / 2 then level = i end end
  return level
end

-- Liest Leitungen und Geräte und stellt fest, wer an wem hängt.
local function read_net()
  local started = os.clock()
  local racks, names = {}, {}
  map.by_key = {}
  for i, r in ipairs(map.everything) do racks[i], names[r.key], map.by_key[r.key] = r.rack, r.name, r end
  local c = Cables.read(racks)
  for _, l in ipairs(c.links) do l.level = level_of(l.z) end
  local feet = {}
  for key, node in pairs(c.nodes) do
    local place = try(function() local l = node.actor:K2_GetActorLocation(); return { x = l.X + 0, y = l.Y + 0, z = l.Z + 0 } end) or node.ports[1]
    if place then
      node.x, node.y, node.level = place.x, place.y, level_of(place.z)
      local size = map.sizes[node.class]
      feet[key] = size and (size.auto and on_grid(node.actor, size) or foot_of(node.actor, size, size.middle))
    else
      c.nodes[key] = nil
    end
  end
  map.cables, map.net, map.on_way, map.merged = c, Net.build(c, names, map.titles), {}, {}
  Tools.number(map.net, T.title)
  Tools.units(map.net, Cables.device_name)
  for _, g in ipairs(map.net.groups) do
    g.foot = g.look ~= "tower" and feet[g.nodes[1].key]
    if not g.foot then                               -- Rechteck um alle Buchsen
      local x1, y1, x2, y2 = g.x, g.y, g.x, g.y
      for _, node in ipairs(g.nodes) do
        for _, p in ipairs(node.ports) do x1, y1, x2, y2 = math.min(x1, p.x), math.min(y1, p.y), math.max(x2, p.x), math.max(y2, p.y) end
      end
      g.foot = { cx = (x1 + x2) / 2, cy = (y1 + y2) / 2, hx = math.max(SMALL_HALF, (x2 - x1) / 2 + 4), hy = math.max(SMALL_HALF, (y2 - y1) / 2 + 4), yaw = 0 }
    end
  end
  -- Wo die Werkzeuge ein Gerät finden: { foot, level, name }
  map.foot = {}
  for _, it in ipairs(map.items) do map.foot[it.r.key] = { foot = it.foot, level = it.level, name = it.r.name } end
  for _, g in ipairs(map.net.groups) do map.foot[g] = { foot = g.foot, level = g.level, name = g.label } end
  for _, u in ipairs(map.net.units) do if u.parent then map.foot[u] = map.foot[u.parent] end end
  -- Die Fläche jedes Geräts, damit die Leitungen genau darunter enden
  map.areas = {}
  local function area(foot)
    local t = math.rad(foot.yaw)
    local co, si = math.abs(math.cos(t)), math.abs(math.sin(t))
    return { x = foot.cx, y = foot.cy, hx = foot.hx * co + foot.hy * si, hy = foot.hx * si + foot.hy * co }
  end
  for _, it in ipairs(map.items) do map.areas[it.r.key] = area(it.foot) end
  for _, g in ipairs(map.net.groups) do for _, node in ipairs(g.nodes) do map.areas[node.key] = area(g.foot) end end
  for g, color in pairs({ [C.HIGH] = c.high, [C.MEDIUM] = c.medium }) do
    local add = math.max(0, DARKEST - math.max(color.R, color.G, color.B))
    C.CABLE[g] = { R = color.R + add, G = color.G + add / 4, B = color.B + add / 4, A = 1 }
  end
  if not cables_logged then
    cables_logged = true
    for _, g in ipairs({ C.HIGH, C.MEDIUM }) do DCT.log(L"Farbe %s: %.3f, %.3f, %.3f", Cables.NAMES[g], C.CABLE[g].R, C.CABLE[g].G, C.CABLE[g].B) end
    local told = {}
    for _, g in ipairs(map.net.groups) do
      local class = g.nodes[1].class
      if g.look == "machine" and not told[class] then
        told[class] = true
        DCT.log(L"Gerät %s: %s, im Spiel \"%s\", Farbe %s, %.0f x %.0f cm", class, g.label or L"ohne Namen", map.titles[class] or "?", g.task, 2 * g.foot.hx, 2 * g.foot.hy)
      end
    end
    DCT.log(L"Leitungen: %d gefunden, %d gelesen, %d nicht eingesteckt, %d Vorschau vom Spiel, %d nicht zugeordnet, %d ohne bekannten Weg, %d über die Stecker zugeordnet, %d Buchsen, %.0f ms",
      c.routes, #c.links, c.empty, c.helpers, c.lost, c.guessed, c.matched, c.ports, (os.clock() - started) * 1000)
    DCT.log(L"Leitungen: Selbstprüfung %d von %d gleich, Sorten %s", c.same, c.checked, c.kinds)
    for what, n in pairs(c.unknown) do DCT.log(L"Weg unbekannt: %s, %d Stück", what, n) end
    if c.lost + c.guessed > 0 then log_cables() end   -- schreibt auf, wo das Spiel die Wege ablegt
  end
end

-- Strecken einer Sorte auf der Karte, in cm. Zusammengefasst wird nur einmal je Drehung und Ebene.
local function strokes(g, links)
  local lines = {}
  for _, l in ipairs(links) do
    if l.group == g and l.level == map.level then
      local line = {}
      for i, p in ipairs(Cables.line(l, map.areas[l.source], map.areas[l.owner])) do line[i] = { Map.to_map(map.shown_angle, p.x, p.y) } end
      lines[#lines + 1] = line
    end
  end
  return Cables.merge(lines)
end

-- Die Legende unter der Karte, links neben den Knöpfen
local function build_legend(m)
  local s = DCT.ui.style()
  local rows = new("VerticalBox", m.tree)
  local function row(title, items, title2, items2)
    local line = new("HorizontalBox", m.tree)
    rows:AddChildToVerticalBox(line):SetPadding(pad(0, 1, 0, 1))
    put(line, fixed(m.tree, DCT.ui.text(m.tree, title, LEGEND_SIZE, s.TextMuted, "Regular"), 71), 0)
    local function show_items(list)
      for i, it in ipairs(list) do
        local spot = fixed(m.tree, DCT.ui.box(m.tree, it[2], it[2], 3, 0, pad(0, 0, 0, 0)), 12)
        spot:SetHeightOverride(12)
        put(line, spot, i == 1 and 0 or 8)
        put(line, DCT.ui.text(m.tree, it[1], LEGEND_SIZE, s.Text, "SemiBold"), 5)
      end
    end
    show_items(items)
    if title2 then
      put(line, DCT.ui.text(m.tree, title2, LEGEND_SIZE, s.TextMuted, "Regular"), 20)
      put(line, DCT.ui.text(m.tree, "", LEGEND_SIZE, s.TextMuted, "Regular"), 9)
      show_items(items2)
    end
  end
  local kinds, groups, t = {}, {}, C.TASK
  for i, kind in ipairs(KINDS) do kinds[i] = { kind, COLORS[i].hover } end
  for g = 1, LAST_GROUP do if GROUP_COLORS[g] then groups[#groups + 1] = { group_letter(g), GROUP_COLORS[g] } end end
  row(L"Geräte", kinds, L"Gruppe", groups)
  row(L"Anlagen", { { L"Hochspannung", t.high[1] }, { L"Mittelspannung", t.medium[1] }, { L"Trafo", t.power[1] }, { L"Wasser", t.water[1] },
    { L"Kühlung", t.cooling[1] }, { L"Schreibtisch", t.desk[1] }, { L"Werkbank", t.bench[1] }, { L"Roboter", t.robot[1] } })
  row(L"Bauteile", { { L"Bodenregal", C.SHELF.floor }, { L"Wandregal", C.SHELF.wall }, { L"Stellwand", C.WALL }, { L"Strahlungswand", C.SHIELD } })
  put(m.footer, fixed(m.tree, rows, LEGEND_W), 0)
end

-- Aus Strecken werden Rechtecke. Jede Sorte hat ihre eigene Spur, so liegt nie eine auf der anderen.
local function add_strokes(out, g, list, thick, lane)
  local fit = map.fit
  local shift, color = math.floor((C.LANE[g] - 2.5) * lane + 0.5), C.CABLE[g]
  for _, l in ipairs(list) do
    local x1, y1 = Map.to_px(fit, l[1], l[2])
    local x2, y2 = Map.to_px(fit, l[3], l[4])
    x1, y1, x2, y2 = math.floor(x1 + 0.5) + shift, math.floor(y1 + 0.5) + shift, math.floor(x2 + 0.5) + shift, math.floor(y2 + 0.5) + shift
    if math.max(x1, x2) > -OVER and math.min(x1, x2) < MAP_W + OVER and math.max(y1, y2) > -OVER and math.min(y1, y2) < MAP_H + OVER then
      local dx, dy = x2 - x1, y2 - y1
      local cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
      if dx == 0 and dy == 0 then                    -- zu kurz, um es zu sehen
      elseif dy == 0 then out[#out + 1] = { color, cx, cy, math.abs(dx) + thick, thick }
      elseif dx == 0 then out[#out + 1] = { color, cx, cy, thick, math.abs(dy) + thick }
      else out[#out + 1] = { color, cx, cy, math.sqrt(dx * dx + dy * dy) + thick, thick, math.deg(math.atan(dy / dx)) } end
    end
  end
end

-- Breite einer Leitung und Abstand der Spuren in Bildpunkten
local function widths()
  local lane = math.max(2, math.floor(5.7 * map.fit.scale + 0.5))
  return math.max(1, math.floor(3.4 * map.fit.scale + 0.5)), lane
end

function paint_cables()
  if not map.fit then return end
  local id = map.shown_angle .. " " .. map.level
  if not map.merged[id] then
    map.merged[id] = {}
    for g = 1, #C.CABLE do map.merged[id][g] = strokes(g, map.cables.links) end
  end
  local out, thick, lane = {}, widths()
  for g = 1, #C.CABLE do if shown[g] then add_strokes(out, g, map.merged[id][g], thick, lane) end end
  map.wires.set(out)
end

function paint_lit()
  if not map.fit then return end
  local keys = {}
  if map.focus then for i, node in ipairs(map.focus.nodes) do keys[i] = node.key end
  else for i, k in ipairs(picked) do keys[i] = k end end
  local out, thick, lane = {}, widths()
  map.on_way = {}
  if #keys > 0 then
    local by = {}
    for l in pairs(Net.trace(map.net, keys, map.focus ~= nil)) do
      if shown[l.group] then by[#by + 1] = l end
      if map.net.at[l.source] then map.on_way[map.net.at[l.source]] = true end
    end
    if map.focus then map.on_way[map.focus] = true end
    for g = 1, #C.CABLE do add_strokes(out, g, strokes(g, by), thick + 1, lane) end
  end
  local dark = map.mode == "problems" or map.mode == "outage" and map.out ~= nil
  if map.mode == "outage" and map.summary then       -- was nichts mehr führt, leuchtet in seiner eigenen Farbe
    local by = {}
    for _, l in ipairs(map.summary.lines) do if shown[l.group] then by[#by + 1] = l end end
    for g = 1, #C.CABLE do add_strokes(out, g, strokes(g, by), thick + 1, lane) end
  end
  map.lit.set(out)
  local clear = dark and C.DARK or #keys > 0 and C.DIMMED or 1
  if clear ~= map.wires.clear then map.wires.clear = clear; map.wires.canvas:SetRenderOpacity(clear) end
end

-- Arbeitet weiter, bis alles liegt. Gibt true zurück, solange noch etwas fehlt.
local function work_on()
  for _, p in ipairs({ map.lit, map.ground, map.wires }) do
    if not p.done() then
      p.step(WORK)
      return true
    end
  end
  if not map.told then
    map.told = true
    DCT.log(L"Karte gezeichnet: %d Flächen am Boden, %d Leitungsstücke, %.0f ms seit dem Öffnen", #map.ground.items, #map.wires.items, (os.clock() - map.opened) * 1000)
  end
  return false
end

map_menu = DCT.ui.menu({
  title = L"Karte", width = 1260, height = 1006, close_button = false,
  build = function(m)
    if not m.keep then                               -- Fenster geht gerade auf, sonst nur neu zeichnen
      local started = os.clock()
      map = read_map()
      map.opened = started
      read_net()
      T.read_problems()
      picked_racks(map.everything)
      m.keep = {}
      build_map_top(m)
    end
    build_frame(m)
    paint_map(m)
    build_legend(m)
    m:button(L"Zur Liste", "Secondary", function() note, home = nil, list_menu; show(list_menu) end)
    m:button(L"Umbenennen", "Primary", function()
      if #picked == 0 then note = L"Klick zuerst mindestens ein Gerät an."; update_map(); return end
      note, pending, home = nil, nil, map_menu
      show(name_menu)
    end)
    -- Fünfmal je Sekunde: Welches Gerät ist unter der Maus?
    local ticks = 0
    m.controls[#m.controls + 1] = { update = function()
      ticks = ticks + 1
      local turned = wheel_turned()
      work_on()
      if map.dragging then return end
      if map.grab:IsPressed() then start_drag(m); return end
      if turned ~= 0 and map.side_back and map.side_back:IsHovered() then turned = 0 end   -- dort scrollt es die Liste
      if turned ~= 0 then
        local before, u, v = map.zoom, map.pan_u, map.pan_v
        zoom_by(ZOOM_STEP ^ turned, mouse_on_map())
        if map.zoom ~= before or map.pan_u ~= u or map.pan_v ~= v then note = nil; paint_map(m); update_map() end
        return
      end
      if ticks % 4 ~= 0 then return end
      local now = nil
      for _, b in ipairs(map.boxes) do if b.box:IsHovered() then now = b; break end end
      local group = nil
      if not now then for _, g in ipairs(map.net.groups) do if g.rim and g.rim:IsHovered() then group = g; break end end end
      if now ~= map.box_hovered or group ~= map.hovered_group then
        map.box_hovered, map.hovered, map.hovered_group = now, now and now.it, group
        if map.mode == "outage" and map.hovered ~= map.note_at then note = nil end
        update_map()
      end
    end }
    update_map()
  end,
})

-- Umbenennen ---------------------------------------------------------------------------------------

local function build_confirm(m)
  m:text(pending.title)
  for i = 1, math.min(#pending.changes, MAX_ROWS) do
    local c = pending.changes[i]
    m:item(c.label, L"bisher: " .. c.before)
  end
  if #pending.changes > MAX_ROWS then m:text(L"... und " .. #pending.changes - MAX_ROWS .. L" weitere") end
  m:button(L"Abbrechen", "Secondary", function()
    local undo = pending.undo
    pending = nil
    if undo then show(home) else name_menu:refresh() end
  end)
  m:button(L"Jetzt umbenennen", "Primary", run_pending)
end

local function build_names(m)
  local everything = all_racks()
  local chosen = picked_racks(everything)
  if note then m:text(note) end
  m:text(L"{n} Nummer, {n:02} Nummer zweistellig, {old} jetziger Name, {auto} Name vom Spiel.")
  m:text(L"Nummeriert wird in der Reihenfolge, in der du die Geräte angeklickt hast.")

  local changes, problem, new_name = {}, nil, {}
  local has_pattern = pattern:find("%S") ~= nil
  for i, r in ipairs(chosen) do
    if has_pattern and not problem then
      local name, why = render(pattern, r, i)
      if not name then
        problem = why
      else
        new_name[r] = name
        if name ~= r.name then
          -- Gleich dem Namen vom Spiel: leer lassen, dann zeigt das Spiel ihn selbst.
          changes[#changes + 1] = { rack = r.rack, before = r.name, before_custom = r.custom,
            to = name == r.auto and "" or name, label = name }
        end
      end
    end
  end

  -- Kommt ein Name danach doppelt vor?
  local seen, doubles = {}, 0
  if has_pattern and not problem then
    for _, r in ipairs(everything) do
      local name = new_name[r] or r.name
      seen[name] = (seen[name] or 0) + 1
    end
    for _, r in ipairs(chosen) do if seen[new_name[r]] > 1 then doubles = doubles + 1 end end
  end

  m:text(string.format(L"%d ausgewählt, %d würden sich ändern.", #chosen, #changes))
  if problem then m:text(problem) end
  if doubles > 0 then m:text(L"Achtung: " .. doubles .. L" Namen gäbe es danach mehrfach.") end
  for i = 1, math.min(#chosen, MAX_ROWS) do
    local r = chosen[i]
    local name = not problem and new_name[r]
    m:item(name or r.name, name and (L"bisher: " .. r.name) or r.model)
  end
  if #chosen > MAX_ROWS then m:text(L"... und " .. #chosen - MAX_ROWS .. L" weitere") end

  m:button(L"Zurück", "Secondary", function() note = nil; show(home) end)
  m:button(L"Weiter", "Primary", function()
    if problem then note = nil
    elseif not has_pattern then note = L"Gib oben erst ein Muster ein."
    elseif #changes == 0 then note = L"Es würde sich nichts ändern."
    else pending = { title = #changes .. L" Geräte wirklich umbenennen?", changes = changes } end
    name_menu:refresh()
  end)
end

name_menu = DCT.ui.menu({
  title = L"Umbenennen", width = 820, height = 640, close_button = false,
  build = function(m)
    if not (pending and pending.undo) then
      m:input(L"Neuer Name, z. B. A-{n:02}", function(text)
        pattern, note, pending = text, nil, nil    -- neuer Text: eine offene Bestätigung gilt nicht mehr
        name_menu:refresh()
      end, pattern)
    end
    if pending then build_confirm(m) else build_names(m) end
  end,
})

-- Was main.lua braucht ------------------------------------------------------------------------------

local App = {}

function App.toggle()
  for _, menu in ipairs({ list_menu, name_menu, apply_menu, map_menu }) do
    if menu:is_open() then menu:close(); return end
  end
  if not DCT.game_state() then return end
  note, pending, plan, home = nil, nil, nil, list_menu
  show(list_menu)
end

-- Klick mit Strg oder Shift. Den Klick ohne Taste meldet das ModKit selbst.
local seen = {}
function App.click(modifier, how)
  local menu = list_menu:is_open() and list_menu or map_menu:is_open() and map_menu
  if not menu then return end
  for _, c in ipairs(menu.controls) do
    if c.fn and c.box:IsHovered() then
      if c.pick then
        if not seen[modifier] then seen[modifier] = true; DCT.log(L"%s + Klick kommt an", modifier) end
        c.pick(how)
      else
        c.fn()                                       -- Knöpfe gehen auch mit gehaltener Taste
      end
      return
    end
  end
end

-- Nach dem Laden sind alle Geräte neue Objekte. Alte Verweise dürfen nicht mehr benutzt werden.
function App.new_world()
  world, logged, cables_logged = world + 1, false, false
  clear_picked()
  draft, pending, plan, last, note = {}, nil, nil, nil, nil
end

return App
