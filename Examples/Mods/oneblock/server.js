// OneBlock: one block over the void. Mining it puts another in its place, and the mix changes as you go.
const BLOCK = { x: 0, y: 64, z: 0 };
const SPAWN = { x: 0.5, y: 65, z: 0.5 };

// Each phase starts after this many mined blocks.
const PHASES = [
  { from: 0, name: "Plains", blocks: ["grass_block", "grass_block", "dirt", "oak_log", "oak_log"] },
  { from: 30, name: "Underground", blocks: ["stone", "stone", "cobblestone", "coal_ore", "iron_ore", "oak_log", "dirt"] },
  { from: 100, name: "Deep", blocks: ["deepslate", "stone", "iron_ore", "gold_ore", "redstone_ore", "diamond_ore", "oak_log"] },
];

const phaseAt = (mined) => [...PHASES].reverse().find((p) => mined >= p.from);

export function oneBlock(session) {
  let mined = storage.get("mined") ?? 0;
  let started = storage.get("started") ?? false;
  let placing = false;

  const settle = (player) => {
    player.setSpawnPoint(SPAWN);
    player.teleport(SPAWN);
  };
  session.on("playerJoin", ({ player }) => { if (started) settle(player); });

  game.on("tick", () => {
    if (!world.isLoaded(BLOCK)) return;
    const empty = world.getBlock(BLOCK) === "minecraft:air";

    if (!started) {
      started = true;
      placing = true;
      storage.set("started", true);
      world.setBlock(BLOCK, "minecraft:grass_block");
      for (const player of session.players) settle(player);
      return;
    }

    // Checking the block itself also covers LAN guests, explosions and anything else that removes it.
    if (!empty) {
      placing = false;
    } else if (!placing) {
      placing = true;
      const before = phaseAt(mined);
      mined += 1;
      storage.set("mined", mined);
      const phase = phaseAt(mined);
      if (phase !== before) session.broadcast(`Phase: ${phase.name}`);
      world.setBlock(BLOCK, "minecraft:" + phase.blocks[Math.floor(Math.random() * phase.blocks.length)]);
    }

    for (const player of session.players) {
      if (player.position.y < 40) player.teleport(SPAWN);
    }
  });
}
