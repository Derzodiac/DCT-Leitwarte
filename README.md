# Leitwarte – a control room for DataCenter Tycoon

All racks, mainframes and storage in one window, and a map of your hall with every real cable.

![Leitwarte](Leitwarte/preview.png)

> Unofficial community mod. Not affiliated with or endorsed by the developer of DataCenter Tycoon.

## What it does

- **List:** every rack, mainframe and storage rack. Search, filter, select with Ctrl and Shift. Rename many at once with
  a pattern such as `A-{n:02}`, change mode, group and power. You always see a preview first, and the last change can be undone.
- **Map:** your hall with walls, shelves, machines and every plugged-in cable on its real route: power (also medium and
  high voltage), network, water, drain and coolant. Click a rack and its path lights up, down to the socket number.
- **Problems:** devices that do not run, missing cables, full splitters. Click an entry to jump there.
- **Outage:** what would fail without a device? Only a preview, nothing happens in the game.
- **Search:** type a name and the map jumps there.

English and German, chosen by the language of the game. You can also set it yourself.

## Install

Needs [DCT ModKit](https://github.com/ModworksDCT/DCTModKit) 0.9.1 or newer and UE4SS 4.0.0. The
[ModRack Launcher](https://github.com/ModworksDCT/DCT-Launcher) installs both for you.

By hand: extract the ZIP into `DataCenter Tycoon\DCTMods\`, so that `DCTMods\Leitwarte\mod.json` exists, and restart the game.

**Open:** Home key. You can change the key in the launcher, or in `DCTMods\Leitwarte\config.json`: `{ "key": "F8" }`.

## Good to know

- The map only reads. Changes from the list use the game's own functions, as if you did it by hand. Still, back up your
  save before you use any mod.
- Power on/off only works close to a device, and cloud is handled by contracts. Both are rules of the game.
- Not tested in co-op. It is meant for single player and the host.
- Opening the map of a very big hall takes about half a second.
- Tested with game version 1.0.3.

## Found a bug?

Please report it under [Issues](https://github.com/Derzodiac/DCT-Leitwarte/issues), in English or German.

## License

MIT, see [LICENSE.txt](Leitwarte/LICENSE.txt). `mapmath.lua` comes from the Rack Renamer by p0st21 (MIT).

---

# Leitwarte – der Kontrollraum für DataCenter Tycoon (Deutsch)

Alle Racks, Mainframes und Speicher in einem Fenster, dazu eine Karte deiner Halle mit jeder echten Leitung.

- **Liste:** suchen, filtern, mehrere auswählen, viele auf einmal umbenennen, Modus, Gruppe und An/Aus ändern. Immer mit Vorschau.
- **Karte:** jede eingesteckte Leitung auf ihrem echten Weg. Ein Klick auf ein Rack zeigt seinen Weg bis zur Buchse.
- **Probleme:** Geräte, die nicht laufen, fehlende Leitungen und volle Verteiler.
- **Ausfall:** Was würde ohne dieses Gerät ausfallen? Nur eine Vorschau, im Spiel passiert nichts.
- **Suche:** Name eintippen, die Karte springt hin.

**Einbauen:** am einfachsten mit dem ModRack Launcher. Von Hand: ZIP nach `DataCenter Tycoon\DCTMods\` entpacken und das Spiel
neu starten. **Öffnen:** Taste Pos1. Im Koop nicht getestet. Vor jeder Mod den Spielstand sichern.

**Fehler gefunden?** Bitte unter [Issues](https://github.com/Derzodiac/DCT-Leitwarte/issues) melden, auf Deutsch oder Englisch.
