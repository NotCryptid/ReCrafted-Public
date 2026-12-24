// Skyblock: builds the island once, fills its chest and brings players back when they fall.
const SPAWN = { x: 0.5, y: 65, z: 0.5 };
const CHEST = { x: -2, y: 65, z: 0 };
const LOOT = ["lava_bucket", "ice", "ice", "oak_sapling", "bone_meal", "melon_seeds", "pumpkin_seeds", "sugar_cane"];

function buildIsland() {
  world.edit((e) => {
    for (let x = -3; x <= 3; x++) {
      for (let z = -3; z <= 3; z++) {
        if (x > 0 && z > 0) continue;   // the classic L shape
        e.set({ x, y: 62, z }, "minecraft:dirt");
        e.set({ x, y: 63, z }, "minecraft:dirt");
        e.set({ x, y: 64, z }, "minecraft:grass_block");
      }
    }
    for (let y = 69; y <= 70; y++) {
      for (let x = 1; x <= 5; x++) {
        for (let z = -4; z <= 0; z++) e.set({ x, y, z }, "minecraft:oak_leaves");
      }
    }
    for (let x = 2; x <= 4; x++) {
      for (let z = -3; z <= -1; z++) e.set({ x, y: 71, z }, "minecraft:oak_leaves");
    }
    for (let y = 65; y <= 70; y++) e.set({ x: 3, y, z: -2 }, "minecraft:oak_log");
    e.set(CHEST, "minecraft:chest");
  });
}

export function skyblock(session) {
  let built = storage.get("built") ?? false;
  let filled = storage.get("filled") ?? false;

  const settle = (player) => {
    player.setSpawnPoint(SPAWN);
    player.teleport(SPAWN);
  };
  session.on("playerJoin", ({ player }) => { if (built) settle(player); });

  game.on("tick", () => {
    if (!world.isLoaded(SPAWN) || !world.isLoaded(CHEST)) return;

    if (!built) {
      built = true;
      buildIsland();
      storage.set("built", true);
      for (const player of session.players) settle(player);
      return;
    }

    // The chest exists from the tick after it was placed.
    if (!filled && world.getBlock(CHEST) === "minecraft:chest") {
      filled = LOOT.map((item, slot) => world.setBlockEntityItem(CHEST, slot, { id: "minecraft:" + item, count: 1 })).every(Boolean);
      storage.set("filled", filled);
    }

    for (const player of session.players) {
      if (player.position.y < 40) player.teleport(SPAWN);
    }
  });
}
