# Re:Crafted Mod Template

A starting point for a JavaScript mod: a `/gift` command, a join message, a HUD label, a setting and a key.

```
mod.json          id, name, permissions and which script runs where
Server/main.js    world and players
Client/main.js    HUD, keys and settings
types/            type definitions, so your editor can complete the API
```

## Use it

1. Copy this folder and give it a new name.
2. In `mod.json`, change `modID` (lowercase reverse-DNS, such as `com.you.my_mod`), `name` and `description`.
3. Copy the folder into the `mods` folder of your Re:Crafted data folder:
   `%APPDATA%\.ReCrafted\mods` on Windows, `~/Library/Application Support/ReCrafted/mods` on macOS.
4. Open the game. The mod is listed under Mods.

## Package it

With [Node.js](https://nodejs.org) installed, from the top of this repository:

```sh
node SDK/bin/recrafted-mod.mjs pack path/to/your_mod
```

This checks the mod and writes a `.rcmod` file you can share. `install path/to/your_mod` puts it in the game, and
`help` lists the rest (`test` needs a game version that supports it).

A script can only do what `permissions` lists. See the [wiki](https://github.com/NotCryptid/ReCrafted-Public/wiki) for the full API.
