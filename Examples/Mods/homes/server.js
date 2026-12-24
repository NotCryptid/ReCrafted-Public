// Homes: each player saves one spot with /sethome and returns to it with /home.
const key = (player) => "home:" + player.id;

registry.registerCommand({
  name: "sethome",
  description: "Remember where you are standing.",
  execute: ({ player }) => {
    if (!player) return;
    const { x, y, z } = player.position;
    storage.set(key(player), { x, y, z });
    player.sendMessage("Home set.");
  },
});

registry.registerCommand({
  name: "home",
  description: "Return to your home.",
  execute: ({ player }) => {
    if (!player) return;
    const home = storage.get(key(player));
    if (!home) return player.sendMessage("No home yet. Use /sethome first.");
    player.teleport(home);
  },
});
