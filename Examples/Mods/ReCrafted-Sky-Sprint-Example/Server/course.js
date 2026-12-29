// Lays out the course: lanes of single blocks, side by side, with a checkpoint platform between them.

export const FLOOR = -40; // the lowest the course goes (the grass is at -61)
const JUMPS_PER_STAGE = 8;
const LANE_WIDTH = 10; // too far to jump across, so no shortcuts
const COLORS = ["light_blue", "lime", "yellow", "orange", "pink", "purple", "cyan", "red"];

// `gaps` are the air blocks between two jumps. A jump upwards is never longer than `upGap`.
const LEVELS = {
  easy: { gaps: [1, 2], upGap: 1, sideways: false },
  normal: { gaps: [2, 2, 3], upGap: 2, sideways: true },
  hard: { gaps: [3, 3, 4], upGap: 2, sideways: true },
};

// A tiny random generator: the same seed always gives the same course.
function dice(seed) {
  return (sides) => {
    seed = (seed * 48271) % 2147483647;
    return seed % sides;
  };
}

/** Returns the checkpoint platforms in race order and every block to place. */
export function makeCourse(stages, levelName, seed) {
  const level = LEVELS[levelName] ?? LEVELS.normal;
  const roll = dice(seed);
  const pick = (list) => list[roll(list.length)];
  const pads = [];
  const blocks = [];
  let x = 0;
  let y = FLOOR;
  let z = 0;

  const place = (px, pz, block) => blocks.push({ x: px, y, z: pz, block: `minecraft:${block}` });
  const addPad = (block) => {
    pads.push({ x, y, z });
    for (let dx = -1; dx <= 1; dx++) {
      for (let dz = -1; dz <= 1; dz++) place(x + dx, z + dz, block);
    }
  };

  addPad("gold_block");
  for (let stage = 0; stage < stages; stage++) {
    const forward = stage % 2 === 0 ? 1 : -1; // south, then back north
    const lane = stage * LANE_WIDTH;
    const color = `${COLORS[stage % COLORS.length]}_concrete`;
    z += forward; // step to the edge of the platform

    for (let jump = 0; jump <= JUMPS_PER_STAGE; jump++) {
      const newY = Math.min(FLOOR + 5, Math.max(FLOOR, y + pick([-1, 0, 0, 1])));
      let gap = pick(level.gaps);
      if (newY > y) gap = Math.min(gap, level.upGap);
      y = newY;
      z += forward * (gap + 1);
      // The longest jumps go straight ahead.
      if (level.sideways && gap < 4) x = Math.min(lane + 2, Math.max(lane - 2, x + roll(3) - 1));
      place(x, z, color);
    }

    // A walkway over to the next lane, ending in a checkpoint.
    while (x < lane + LANE_WIDTH - 2) place(++x, z, color);
    x = lane + LANE_WIDTH;
    addPad(stage === stages - 1 ? "emerald_block" : "gold_block");
  }
  return { pads, blocks };
}
