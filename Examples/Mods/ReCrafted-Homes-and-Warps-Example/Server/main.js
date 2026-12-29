// Homes belong to one player, warps to everyone. Both are saved with the world.

const MAX_HOMES = 10;
const VALID_NAME = /^[a-z0-9][a-z0-9_-]{0,23}$/;
const NETHER = ["nether_wastes", "soul_sand_valley", "crimson_forest", "warped_forest", "basalt_deltas"];

// Scripts cannot ask which dimension a player is in, so this guesses from the biome.
function dimensionOf(position) {
  const name = world.getBiome(position)?.replace("minecraft:", "");
  if (!name) return null;
  if (NETHER.includes(name)) return "Nether";
  if (name === "the_end" || name.startsWith("end_") || name === "small_end_islands") return "End";
  return "Overworld";
}

const homesKey = (player) => `homes:${player.id}`;
const load = (key) => /** @type {any} */ (storage.get(key) ?? {});

function cleanName(player, text) {
  const name = String(text).toLowerCase();
  if (VALID_NAME.test(name)) return name;
  player.sendMessage("Names are up to 24 letters, digits, - or _.");
  return null;
}

function savePlace(player, key, name, limit) {
  const places = load(key);
  // Object.hasOwn, so that a name like "constructor" is not mistaken for a saved place.
  if (!Object.hasOwn(places, name) && Object.keys(places).length >= limit) {
    player.sendMessage(`You can save up to ${limit} places. Delete one first.`);
    return;
  }
  const { x, y, z } = player.position;
  places[name] = { x, y, z, dimension: dimensionOf(player.position) };
  storage.set(key, places);
  player.sendMessage(`Saved ${name}.`);
}

function deletePlace(player, key, name) {
  const places = load(key);
  if (!Object.hasOwn(places, name)) return player.sendMessage(`There is no place called ${name}.`);
  delete places[name];
  storage.set(key, places);
  player.sendMessage(`Deleted ${name}.`);
}

function travel(player, key, name) {
  const places = load(key);
  if (!Object.hasOwn(places, name)) return player.sendMessage(`There is no place called ${name}.`);
  const place = places[name];
  const here = dimensionOf(player.position);
  // teleport cannot take you to another dimension.
  if (here && place.dimension && here !== place.dimension) {
    return player.sendMessage(`${name} is in the ${place.dimension}. Go there first.`);
  }
  player.teleport(place);
  // A teleport keeps your fall speed, so fall slowly for two seconds.
  player.addEffect("minecraft:slow_falling", 40);
  world.playSound("entity.enderman.teleport", place);
  player.sendMessage(`Teleported to ${name}.`);
}

function listPlaces(player, key, title) {
  const names = Object.keys(load(key)).sort();
  player.sendMessage(names.length > 0 ? `${title}: ${names.join(", ")}` : `No ${title.toLowerCase()} yet.`);
}

// Registers a command that takes a place name. `fallback` is used when the name is left out.
function nameCommand(name, description, run, { fallback = "", level = 0 } = {}) {
  registry.registerCommand({
    name,
    description,
    permissionLevel: level, // 0: everyone. 2: needs cheats or operator.
    args: [{ name: "name", type: "string", optional: fallback !== "" }],
    execute({ player, args }) {
      if (!player) return;
      const place = cleanName(player, args.name ?? fallback);
      if (place) run(player, place);
    },
  });
}

function listCommand(name, description, run) {
  registry.registerCommand({
    name,
    description,
    execute({ player }) {
      if (player) run(player);
    },
  });
}

nameCommand("sethome", "Save this spot as a home", (p, name) => savePlace(p, homesKey(p), name, MAX_HOMES), { fallback: "home" });
nameCommand("home", "Teleport to one of your homes", (p, name) => travel(p, homesKey(p), name), { fallback: "home" });
nameCommand("delhome", "Delete a home", (p, name) => deletePlace(p, homesKey(p), name), { fallback: "home" });
listCommand("homes", "List your homes", (p) => listPlaces(p, homesKey(p), "Homes"));

nameCommand("setwarp", "Save this spot as a warp", (p, name) => savePlace(p, "warps", name, 100), { level: 2 });
nameCommand("delwarp", "Delete a warp", (p, name) => deletePlace(p, "warps", name), { level: 2 });
nameCommand("warp", "Teleport to a warp", (p, name) => travel(p, "warps", name));
listCommand("warps", "List the warps", (p) => listPlaces(p, "warps", "Warps"));
