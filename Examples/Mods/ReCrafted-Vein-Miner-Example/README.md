# Re:Crafted Vein Miner Example

Chop one log and the trunk comes down. Mine one ore and the whole vein is yours. Up to 64 blocks go in one swing.

- Use the right tool, as usual. If the block would drop nothing, only that block breaks.
- `/veinmine` turns it off and on again, `/veinmine on` and `/veinmine off` set it.
- It does nothing in creative mode.

## Install

Copy this folder into your mods folder (Mods screen, **Open Mods Folder**) and open a world.

## What it shows you

| API | Used for |
|---|---|
| `events.on("blockBreak")` | Reacting to a broken block and changing its drops |
| `world.getBlock`, `world.edit` | Finding and removing connected blocks |
| `registry.registerCommand` | An on/off command with a choice argument |
| `storage` | Remembering the setting for this world |

It asks for `events`, `world.write` and `commands`.

## Limits

- Block events only fire for the host, so it does not work for players who join your LAN world.
- The extra blocks cost no durability, hunger or experience orbs: only the block you hit counts.
- Logs you placed yourself are felled too. Turn it off before taking apart a log cabin.
