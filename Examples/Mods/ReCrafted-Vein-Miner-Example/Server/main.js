// Break one log or ore and everything connected to it breaks too.

const MAX_BLOCKS = 64; // most blocks one swing can break, counting the one you hit

const isLog = (id) => id.endsWith("_log") || id === "minecraft:crimson_stem" || id === "minecraft:warped_stem";
const isOre = (id) => id.endsWith("_ore") || id === "minecraft:ancient_debris";
// An ore and its deepslate form belong to the same vein.
const family = (id) => id.replace("deepslate_", "");
const keyOf = ({ x, y, z }) => `${x},${y},${z}`;

// The blocks of the same family that touch `start`, corners included, nearest first.
function connected(start, block) {
  const wanted = family(block);
  const seen = new Set([keyOf(start)]);
  const found = [];
  const queue = [start];
  while (queue.length > 0) {
    const at = queue.shift();
    for (let dx = -1; dx <= 1; dx++) {
      for (let dy = -1; dy <= 1; dy++) {
        for (let dz = -1; dz <= 1; dz++) {
          const next = { x: at.x + dx, y: at.y + dy, z: at.z + dz };
          if (found.length >= MAX_BLOCKS - 1 || seen.has(keyOf(next))) continue;
          seen.add(keyOf(next));
          if (family(world.getBlock(next)) !== wanted) continue;
          found.push(next);
          queue.push(next);
        }
      }
    }
  }
  return found;
}

const isOn = () => storage.get("enabled") ?? true;

// "lowest" runs after other mods, so a break they cancel never reaches this.
events.on("blockBreak", (e) => {
  // No drops means creative mode or the wrong tool: leave the rest of the vein alone.
  if (!isOn() || e.player.gameMode === "creative" || e.drops.length === 0) return;
  if (!isLog(e.block) && !isOre(e.block)) return;

  const others = connected(e.pos, e.block);
  if (others.length === 0) return;
  world.edit((blocks) => others.forEach((pos) => blocks.set(pos, "minecraft:air")));
  // Removing blocks this way drops nothing, so drop one more share for each of them here.
  e.drops = Array.from({ length: others.length + 1 }, () => e.drops).flat();
}, "lowest");

registry.registerCommand({
  name: "veinmine",
  description: "Turn vein mining on or off",
  args: [{ name: "state", type: "choice", suggestions: ["on", "off"], optional: true }],
  execute({ player, args }) {
    const on = args.state ? args.state === "on" : !isOn();
    storage.set("enabled", on);
    player?.sendMessage(`Vein mining is ${on ? "on" : "off"}.`);
  },
});
