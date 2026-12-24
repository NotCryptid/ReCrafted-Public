// The server side owns the data and moves players.
import { GO, SYNC, HOME } from "../Common/channels.js";

const key = (id) => "home:" + id;
const playerById = (id) => game.players.find((p) => p.id === id);

function tell(player) {
  const home = storage.get(key(player.id));
  if (home) net.sendToPlayer(player, HOME, home);
}

function goHome(player) {
  const home = storage.get(key(player.id));
  if (!home) return player.sendMessage("No home yet. Use /sethome first.");
  player.teleport(home);
}

registry.registerCommand({
  name: "sethome",
  description: "Remember where you are standing.",
  execute: ({ player }) => {
    if (!player) return;
    const { x, y, z } = player.position;
    storage.set(key(player.id), { x, y, z });
    player.sendMessage("Home set.");
    tell(player);
  },
});

registry.registerCommand({
  name: "home",
  description: "Return to your home.",
  execute: ({ player }) => player && goHome(player),
});

net.registerChannel(GO);
net.registerChannel(SYNC);
net.registerChannel(HOME);

// senderId says who asked. Never trust a player id sent inside the data.
net.onPacket(GO, ({ senderId }) => {
  const player = playerById(senderId);
  if (player) goHome(player);
});
net.onPacket(SYNC, ({ senderId }) => {
  const player = playerById(senderId);
  if (player) tell(player);
});
game.on("playerJoin", ({ player }) => tell(player));
