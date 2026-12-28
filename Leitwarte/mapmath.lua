-- Rechenteil der Karte: Wo liegt ein Gerät auf dem Bild?
-- Übernommen aus mapview.lua des Rack Renamers, unter dieser Lizenz:
--
-- MIT License
--
-- Copyright (c) 2026 p0st21
--
-- Permission is hereby granted, free of charge, to any person obtaining a copy
-- of this software and associated documentation files (the "Software"), to deal
-- in the Software without restriction, including without limitation the rights
-- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is
-- furnished to do so, subject to the following conditions:
--
-- The above copyright notice and this permission notice shall be included in all
-- copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
-- SOFTWARE.

local Map = {}

-- World: Unreal X/Y in cm, yaw in degrees (0 = +X, 90 = +Y). Map units: cm, u to the right, v down.

-- World point -> map units for a map whose "up" is world yaw `angle`.
function Map.to_map(angle, x, y)
  local t = math.rad(angle or 0)
  local c, s = math.cos(t), math.sin(t)
  return -x * s + y * c, -(x * c + y * s)
end

-- Footprint -> the rack on the map: centre u, v; size w x h; angle a (degrees, clockwise, -45 < a <= 45, so the
-- text on it stays upright and mostly level); and its bounding box u1, v1, u2, v2.
function Map.place(angle, f)
  local u, v = Map.to_map(angle, f.cx, f.cy)
  local t = math.rad(f.yaw or 0)
  local du, dv = Map.to_map(angle, math.cos(t), math.sin(t))   -- direction of the rack's own X axis
  local a = math.deg(math.atan(dv, du))
  local w, h = 2 * f.hx, 2 * f.hy
  while a > 45 do a = a - 90; w, h = h, w end
  while a <= -45 do a = a + 90; w, h = h, w end
  local r = math.rad(a)
  local bw = math.abs(w / 2 * math.cos(r)) + math.abs(h / 2 * math.sin(r))
  local bh = math.abs(w / 2 * math.sin(r)) + math.abs(h / 2 * math.cos(r))
  return { u = u, v = v, w = w, h = h, a = a, u1 = u - bw, v1 = v - bh, u2 = u + bw, v2 = v + bh }
end

-- Map units -> pixels in the map area.
function Map.to_px(view, u, v)
  return (u - view.cu) * view.scale + view.w / 2, (v - view.cv) * view.scale + view.h / 2
end

return Map
