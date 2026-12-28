-- Alle festen Farben der Karte
local C = {}

local function srgb(r, g, b)
  local function one(v) v = v / 255; return v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4 end
  return { R = one(r), G = one(g), B = one(b), A = 1 }
end
-- Strom, Netzwerk, Zuwasser, Abwasser, Kühlmittel. Auf den Knöpfen heller, sonst sind Blau und Braun schlecht zu lesen.
C.CABLE = { srgb(255, 205, 40), srgb(60, 205, 90), srgb(40, 85, 215), srgb(125, 75, 35), srgb(110, 205, 255) }
-- 6 und 7 sind Hoch- und Mittelspannung. Ihre Farben kommen beim Lesen aus dem Spiel, diese hier gelten nur, falls das
-- nicht klappt. Beide liegen in der Spur vom Strom und gehören zu seinem Knopf.
C.HIGH, C.MEDIUM = 6, 7
C.CABLE[C.HIGH], C.CABLE[C.MEDIUM] = srgb(190, 20, 30), srgb(255, 95, 40)
C.LANE = { 1, 2, 3, 4, 5, 1, 1 }
C.CABLE_TEXT = { C.CABLE[1], C.CABLE[2], srgb(110, 150, 255), srgb(205, 140, 85), C.CABLE[5] }
C.DIMMED = 0.6           -- so kräftig sind die übrigen Leitungen, wenn etwas angeklickt ist
C.WALL = srgb(150, 158, 172)
C.SHIELD = srgb(112, 104, 96)
C.SHELF = { floor = srgb(76, 92, 122), wall = srgb(84, 70, 118) }
C.SHELF_TEXT = { floor = srgb(140, 165, 205), wall = srgb(170, 145, 220) }
-- Feste Farben der Geräte nach ihrer Aufgabe: Rand und Fläche
C.TASK = {
  high = { srgb(190, 20, 30), srgb(66, 26, 38) }, medium = { srgb(255, 95, 40), srgb(68, 42, 38) }, power = { srgb(255, 205, 40), srgb(62, 58, 38) },
  data = { srgb(60, 205, 90), srgb(28, 66, 44) }, water = { srgb(40, 85, 215), srgb(28, 44, 92) }, drain = { srgb(125, 75, 35), srgb(56, 42, 34) },
  cooling = { srgb(110, 205, 255), srgb(32, 66, 88) }, desk = { srgb(150, 160, 180), srgb(52, 60, 78) }, bench = { srgb(205, 150, 95), srgb(74, 56, 42) },
  robot = { srgb(60, 200, 190), srgb(26, 72, 72) }, other = { srgb(120, 130, 150), srgb(46, 53, 68) },
}
C.RIM = srgb(120, 135, 165)                  -- Rand von Verteilern ohne Racks
C.LIT = srgb(255, 255, 255)
-- Randfarben der Türme. Ihre Racks haben denselben Rand.
C.TOWER = { srgb(255, 90, 90), srgb(255, 150, 220), srgb(170, 120, 255), srgb(90, 220, 220), srgb(255, 205, 150), srgb(190, 235, 90),
  srgb(255, 120, 30), srgb(120, 160, 255), srgb(230, 110, 180), srgb(150, 230, 170), srgb(215, 180, 130) }
-- Fehlersuche und Ausfall-Vorschau: läuft nicht, läuft langsamer, Hinweis. Rand und Fläche
C.ALARM = { { srgb(255, 80, 75), srgb(110, 26, 32) }, { srgb(255, 165, 50), srgb(92, 58, 18) }, { srgb(240, 205, 70), srgb(70, 60, 24) } }
-- Fehlt eine Sorte: Rand in ihrer Farbe, Fläche dunkel in derselben Farbe
function C.lost(g)
  local c = C.CABLE[g]
  return { C.CABLE_TEXT[g] or c, { R = c.R * 0.16 + 0.004, G = c.G * 0.16 + 0.006, B = c.B * 0.16 + 0.012, A = 1 } }
end
C.DARK = 0.45            -- so kräftig ist die übrige Karte, während Fehler oder Ausfälle gezeigt werden

return C
