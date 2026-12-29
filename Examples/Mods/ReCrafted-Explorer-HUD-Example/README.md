# Re:Crafted Explorer HUD Example

A small panel with your coordinates, the matching Nether or Overworld position, the biome, your heading and speed, and the way back to a marker you drop.

- **H** shows or hides the panel.
- **M** drops a marker where you stand. Press it again next to the marker to clear it.
- **Options > Mod Settings > Explorer HUD** picks what is shown and in which corner.

Both keys can be rebound under **Options > Controls**.

## Install

Copy this folder into your mods folder (Mods screen, **Open Mods Folder**) and open a world.

## What it shows you

| API | Used for |
|---|---|
| `game.settings` | A settings tab with toggles, a choice and a button |
| `game.keybinds` | Two rebindable keys |
| `ui.hud`, `ui.state` | A panel that redraws when its values change |
| `world.getBiome`, `world.getHeight` | Reading the world around the player |
| `game.scheduler` | Updating four times a second |
| `storage` | Keeping the marker when you leave the world |

It is all in `Client/main.js` and asks for no permissions.

The mod API does not report which way you look or which dimension you are in. The heading comes from how you move, and the dimension is guessed from the biome.
