# Example mods

Copy a folder into your `mods` folder, or package it with `node SDK/bin/recrafted-mod.mjs pack <folder>` from the top of this repository.

`homes`, `timber` and the [mod template](../../Templates/Mods/ReCrafted-Mod-Template) split their scripts by side:

```
Server/main.js    the world and players (singleplayer and a LAN host)
Client/main.js    HUD, keys and settings (each player's own window)
Common/           files both sides import
```

| Mod | Shows | Needs |
| --- | --- | --- |
| `homes` | client and server scripts talking: commands, a key, a HUD line, a setting, saved data | |
| `timber` | reacting to mining and changing blocks on the server, with an on/off key on the client | |
| `gold_rush` | a custom game with options, a scoreboard and a HUD | |
| `crystal_world` | biomes, ores, structures and a world type with its own terrain | a build with worldgen support |
| `oneblock` | a custom game in a void world, where mined blocks are replaced | a build with void world support |
| `skyblock` | a custom game that builds an island and fills a chest | a build with void world support |
| `ReCrafted-Explorer-HUD-Example` | a client-only HUD with settings, keybinds and a marker; no permissions | |
| `ReCrafted-Homes-and-Warps-Example` | commands with arguments and permission levels, saved per player and per world | |
| `ReCrafted-Sky-Sprint-Example` | a parkour race as a custom game, with its own game mode, world type and result screen | |
| `ReCrafted-Vein-Miner-Example` | block break events: felling a whole trunk or ore vein | |

"A build with ... support" means newer than the first 0.1.0 open beta builds. Older ones load these mods but leave the new parts out.

`oneblock`, `skyblock`, `gold_rush` and `ReCrafted-Sky-Sprint-Example` are games: pick them under **Game** when you create a world.

`homes` and `ReCrafted-Homes-and-Warps-Example` both register `/sethome` and `/home`, so install only one of them.
