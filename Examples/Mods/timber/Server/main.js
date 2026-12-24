// Timber: breaking a log also breaks the logs of the same kind connected above it.
import { TOGGLE, SYNC, STATE } from "../Common/channels.js";

const LIMIT = 64;

// Each player's choice is kept on the server, which is where the logs fall.
const isOn = (id) => storage.get("on:" + id) !== false;
const playerById = (id) => game.players.find((p) => p.id === id);
const tell = (player) => net.sendToPlayer(player, STATE, { on: isOn(player.id) });

net.registerChannel(TOGGLE);
net.registerChannel(SYNC);
net.registerChannel(STATE);
net.onPacket(TOGGLE, ({ senderId }) => {
  const player = playerById(senderId);
  if (!player) return;
  storage.set("on:" + player.id, !isOn(player.id));
  tell(player);
});
net.onPacket(SYNC, ({ senderId }) => {
  const player = playerById(senderId);
  if (player) tell(player);
});
game.on("playerJoin", ({ player }) => tell(player));

game.on("blockBroken", ({ player, pos, block }) => {
  if (!block.endsWith("_log") || player.gameMode !== "survival" || !isOn(player.id)) return;
  const seen = new Set([`${pos.x},${pos.y},${pos.z}`]);
  const queue = [pos];
  let felled = 0;
  while (queue.length > 0 && felled < LIMIT) {
    const from = queue.shift();
    // The blocks above and around, never below, so a stump stays put.
    for (let dy = 0; dy <= 1; dy++) {
      for (let dx = -1; dx <= 1; dx++) {
        for (let dz = -1; dz <= 1; dz++) {
          const next = { x: from.x + dx, y: from.y + dy, z: from.z + dz };
          const key = `${next.x},${next.y},${next.z}`;
          if (seen.has(key) || felled >= LIMIT) continue;
          seen.add(key);
          if (world.getBlock(next) !== block) continue;
          world.setBlock(next, "minecraft:air");
          world.spawnItem(block, { x: next.x + 0.5, y: next.y + 0.5, z: next.z + 0.5 }, 1);
          queue.push(next);
          felled++;
        }
      }
    }
  }
});
