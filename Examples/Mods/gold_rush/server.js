// Gold Rush: runs on the host. Re:Crafted players see the HUD and the result screen, vanilla players the sidebar and the title.
export function goldRush(session) {
  const practice = session.gameMode?.id === "practice";
  const ore = new Set(["minecraft:gold_ore", "minecraft:deepslate_gold_ore"]);
  const pickaxe = "minecraft:" + session.options.pickaxe;
  const total = session.options.minutes * 60;

  const left = ui.state(total);
  const running = ui.state(false);
  const scores = ui.state({});   // player id -> { name, gold }
  let stopClock = null;

  game.scoreboard.create("gold", "Gold");
  game.scoreboard.show("gold");

  const clock = () => `${Math.floor(left.value / 60)}:${String(left.value % 60).padStart(2, "0")}`;
  const ranking = () => Object.values(scores.value).sort((a, b) => b.gold - a.gold);

  session.hud((player) => ui.column({ spacing: 3, padding: 4, width: 90 },
    ui.row({ align: "center" }, ui.item("minecraft:raw_gold"), ui.text(scores.value[player.id]?.gold ?? 0).size(1.5)),
    !practice && running.value && [
      ui.text(clock()).color(left.value <= 10 ? "red" : "muted"),
      ui.progress(left, total),
    ],
  ), { anchor: "top-left", style: "recrafted" });

  const enter = (player) => {
    if (scores.value[player.id]) return;
    scores.update((all) => { all[player.id] = { name: player.name, gold: 0 }; });
    game.scoreboard.set("gold", player, 0);
    if (!player.inventory.items().some((item) => item?.id === pickaxe)) player.give(pickaxe);
    if (session.worldType?.options.torches && !player.inventory.items().some((item) => item?.id === "minecraft:torch")) player.give("minecraft:torch", 32);
  };

  const finish = () => {
    stopClock?.();
    running.value = false;
    const top = ranking();
    const line = top.length > 0 ? `${top[0].name} wins with ${top[0].gold} gold` : "Nobody dug any gold";
    game.title.show({ title: "Time's up", subtitle: line, stay: 80 });
    session.broadcast(line);
    session.screen(() => ui.column({ spacing: 5, width: 200 },
      ranking().map((r, i) => ui.row(ui.text(`${i + 1}. ${r.name}`).grow(), ui.text(r.gold).color("gold"))),
      ui.divider(),
      ui.button("Play Again", start).primary(),
    ), { title: "Time's up", style: "vanilla" });
  };

  const start = () => {
    if (running.value) return;
    ui.screen.close();
    left.value = total;
    running.value = true;
    scores.value = {};
    for (const player of session.players) enter(player);
    session.broadcast(`Dig! You have ${session.options.minutes} min.`);
    stopClock = game.scheduler.every(20, () => {
      left.value -= 1;
      if (left.value <= 0) finish();
    });
  };

  session.on("playerJoin", ({ player }) => {
    enter(player);
    if (!practice) start();
  });
  session.on("blockBroken", ({ player, block }) => {
    if (!ore.has(block) || (!practice && !running.value) || !scores.value[player.id]) return;
    scores.update((all) => { all[player.id].gold += 1; });
    game.scoreboard.set("gold", player, scores.value[player.id].gold);
  });
}
