# Re:Crafted Sky Sprint Example

A custom game: a parkour course of coloured blocks high above a meadow, with a checkpoint after every stage and a clock to beat. Each new world gets its own course.

## Play

1. Copy this folder into your mods folder (Mods screen, **Open Mods Folder**).
2. On **Create World**, pick **Sky Sprint** under **Game**.
3. Under **Options** choose the number of stages (2 to 8) and how hard the jumps are.

The clock starts when you leave the gold platform, and the emerald platform is the finish. If you fall you go back to your last checkpoint. `/sprint checkpoint` does that by hand, and `/sprint restart` starts over. On a LAN world everyone races the same course.

## What it shows you

| API | Used for |
|---|---|
| `games` in `mod.json` | A Create World entry with its own game mode, world type, rules and options |
| `session` | Options, players, the HUD and chat messages for this game |
| `world.isLoaded`, `world.edit` | Building the course as its chunks load |
| `game.scheduler` | Watching the racers |
| `game.title`, `game.bossbar`, `game.scoreboard` | Announcements, the leader's progress and finish counts |
| `ui.hud`, `ui.screen`, `ui.button` | Your checkpoint and best time, and the result screen |
| `storage` | The course seed and best times |
| `registry.registerCommand` | `/sprint` |

`Server/course.js` lays out the blocks and `Server/main.js` runs the race. A game's server script has to be named in `mod.json` (`"main.server"`), even in a `Server/` folder.
