/// <reference path="../types/recrafted.d.ts" />
// Runs where the world is simulated: singleplayer and a LAN host.

game.on("playerJoin", ({ player }) => {
  player.sendMessage("My Mod is loaded. Try /gift");
});

registry.registerCommand({
  name: "gift",
  description: "Gives you some bread.",
  args: [{ name: "count", type: "int", optional: true, min: 1, max: 64 }],
  execute: ({ player, args }) => {
    if (!player) return;
    const count = args.count ?? 3;
    player.give("minecraft:bread", count);
    player.sendMessage(`Here is ${count} bread.`);
  },
});
