// Sky Sprint runs on the host. The game calls skySprint each time the world is opened.
import { FLOOR, makeCourse } from "./course.js";

// 20 ticks are one second.
function formatTime(ticks) {
  const seconds = ticks / 20;
  return `${Math.floor(seconds / 60)}:${(seconds % 60).toFixed(2).padStart(5, "0")}`;
}

// Whether a position is over a 3x3 platform, and whether it is standing on it.
const isOver = (at, pad) => Math.abs(at.x - pad.x - 0.5) < 1.8 && Math.abs(at.z - pad.z - 0.5) < 1.8;
const standsOn = (at, pad) => isOver(at, pad) && Math.abs(at.y - pad.y - 1) < 0.5;

export function skySprint(session) {
  const stages = session.options.stages;

  // The seed is saved, so the course stays the same every time you open the world.
  let seed = Number(storage.get("seed") ?? 0);
  if (!seed) {
    seed = 1 + Math.floor(Math.random() * 2147483646);
    storage.set("seed", seed);
  }
  const course = makeCourse(stages, session.options.jumps, seed);
  const runs = new Map(); // player id -> this attempt
  const changes = ui.state(0); // the HUD redraws when this changes

  // Saved per world. Both are 0 until the player has finished once.
  const bestTime = (player) => Number(storage.get(`best:${player.id}`) ?? 0);
  const finishCount = (player) => Number(storage.get(`finishes:${player.id}`) ?? 0);
  const reached = (player) => runs.get(player.id)?.checkpoint ?? 0;

  game.scoreboard.create("finishes", "Finishes");
  game.scoreboard.show("finishes");

  // Blocks can only be placed in loaded chunks, so keep trying until all of them are in.
  let missing = course.blocks;
  game.scheduler.every(10, () => {
    const ready = missing.filter((b) => world.isLoaded(b));
    if (ready.length === 0) return;
    world.edit((edit) => ready.forEach((b) => edit.set(b, b.block)));
    missing = missing.filter((b) => !ready.includes(b));
  });

  function refresh() {
    const leader = [...session.players].sort((a, b) => reached(b) - reached(a))[0];
    if (leader) {
      const name = reached(leader) > 0 ? `${leader.name} leads` : "Sky Sprint";
      game.bossbar.set("race", { name, value: reached(leader), max: stages, color: "green" });
    }
    changes.value++;
  }

  function teleportTo(player, pad) {
    player.teleport({ x: pad.x + 0.5, y: pad.y + 1, z: pad.z + 0.5 });
  }

  function restart(player) {
    runs.set(player.id, { checkpoint: 0, start: null, finished: false });
    teleportTo(player, course.pads[0]);
    refresh();
  }

  function finish(player, run) {
    run.finished = true;
    const time = game.tick - run.start;
    const record = bestTime(player) === 0 || time < bestTime(player);
    if (record) storage.set(`best:${player.id}`, time);
    storage.set(`finishes:${player.id}`, finishCount(player) + 1);
    game.scoreboard.set("finishes", player, finishCount(player));

    game.title.show({ title: "Finished!", subtitle: formatTime(time), stay: 60 }, player);
    session.broadcast(`${player.name} finished in ${formatTime(time)}${record ? ", a new best" : ""}. /sprint restart to race again.`);
    world.playSound("ui.toast.challenge_complete", player.position);
    ui.screen.open(
      ui.column({ spacing: 5, width: 180 },
        ui.text(`Your time: ${formatTime(time)}`),
        ui.text(`Best time: ${formatTime(bestTime(player))}`).color("gold"),
        ui.divider(),
        ui.button("Race again", (who) => {
          ui.screen.close(who);
          restart(who);
        }).primary(),
        ui.button("Close", (who) => ui.screen.close(who)),
      ),
      { to: player, title: "Sky Sprint" },
    );
  }

  function reachCheckpoint(player, run) {
    run.checkpoint++;
    if (run.checkpoint === course.pads.length - 1) {
      finish(player, run);
    } else {
      const subtitle = formatTime(game.tick - run.start);
      game.title.show({ title: "Checkpoint", subtitle, fadeIn: 5, stay: 25, fadeOut: 10 }, player);
      world.playSound("entity.experience_orb.pickup", player.position);
    }
    refresh();
  }

  session.hud((player) => {
    changes.value; // reading a state is what makes the HUD redraw when it changes
    const best = bestTime(player);
    return ui.column({ padding: 4, spacing: 2, background: "#80000000" },
      ui.text(`Checkpoint ${reached(player)} / ${stages}`),
      ui.text(best ? `Best ${formatTime(best)}` : "No best time yet").color("gold"),
    );
  }, { anchor: "top-left" });

  session.on("playerJoin", ({ player }) => {
    game.scoreboard.set("finishes", player, finishCount(player));
    player.sendMessage("The clock starts when you leave the gold platform. Head south.");
    player.sendMessage("/sprint checkpoint and /sprint restart take you back.");
    restart(player);
  });

  game.scheduler.every(2, () => {
    for (const player of session.players) {
      const run = runs.get(player.id);
      if (!run) continue;
      const at = player.position;
      if (at.y < FLOOR - 3) { // fell off
        teleportTo(player, course.pads[run.checkpoint]);
        continue;
      }
      if (run.finished) continue;
      if (run.start === null) {
        if (isOver(at, course.pads[0])) continue;
        run.start = game.tick;
      }
      game.title.actionBar(formatTime(game.tick - run.start), player);
      const next = course.pads[run.checkpoint + 1];
      if (standsOn(at, next)) reachCheckpoint(player, run);
    }
  });

  registry.registerCommand({
    name: "sprint",
    description: "Go back to your checkpoint, or start over",
    args: [{ name: "action", type: "choice", suggestions: ["checkpoint", "restart"] }],
    execute({ player, args }) {
      const run = player && runs.get(player.id);
      if (!run) return;
      ui.screen.close(player);
      if (args.action === "restart") restart(player);
      else teleportTo(player, course.pads[run.checkpoint]);
    },
  });
}
