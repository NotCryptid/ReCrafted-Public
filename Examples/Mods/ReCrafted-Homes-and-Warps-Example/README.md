# Re:Crafted Homes and Warps Example

Save places and teleport back to them.

| Command | What it does |
|---|---|
| `/sethome [name]` | Saves where you stand. Without a name it is called `home` |
| `/home [name]` | Takes you there |
| `/delhome [name]` | Forgets it |
| `/homes` | Lists your homes |
| `/warp <name>`, `/warps` | Goes to, or lists, places shared by everyone |
| `/setwarp <name>`, `/delwarp <name>` | Manages warps. Needs cheats or operator rights |

Each world keeps its own list. You get up to 10 homes. Homes and warps work inside one dimension: go to the Nether before using a Nether home.

## Install

Copy this folder into your mods folder (Mods screen, **Open Mods Folder**) and open a world.

## What it shows you

| API | Used for |
|---|---|
| `registry.registerCommand` | Commands with optional arguments and permission levels |
| `storage` | Saving data per player and per world |
| `player.teleport`, `player.addEffect` | Moving a player and landing safely |
| `world.getBiome`, `world.playSound` | Guessing the dimension and playing a sound |
| `player.sendMessage` | Chat replies to one player |

It asks for the `commands` permission only.
