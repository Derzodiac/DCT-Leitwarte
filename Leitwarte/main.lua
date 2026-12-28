-- Leitwarte: Kontrollraum für DataCenter Tycoon. Hier stehen nur die Tasten, alles andere lädt beim ersten Öffnen
-- (app.lua). Erst dann ist sicher bekannt, in welcher Sprache das Spiel läuft.

local cfg = DCT.config({ key = "HOME", ctrl = false, language = "auto" })   -- HOME ist die Taste Pos1
local app = nil

local function toggle()
  if not app then
    if not DCT.game_state() then return end
    require("lang").choose(cfg.language)
    app = require("app")
  end
  app.toggle()
end

local ok, err = pcall(DCT.key, cfg.key, cfg.ctrl == true and { "CONTROL" } or nil, toggle)
if not ok then DCT.warn("Key '%s' does not work: %s", tostring(cfg.key), tostring(err)) end

for modifier, how in pairs({ CONTROL = "add", SHIFT = "range" }) do
  local fine, why = pcall(DCT.key, "LEFT_MOUSE_BUTTON", { modifier }, function() if app then app.click(modifier, how) end end)
  if not fine then DCT.warn("%s + click does not work: %s", modifier, tostring(why)) end
end

DCT.on("map_loaded", function() if app then app.new_world() end end)
DCT.on("mods_loaded", function() DCT.log("Leitwarte loaded (ModKit %s)", DCT.version) end)
