// Everything here runs in a client script and only reads the world, so the mod needs no permissions.

const NETHER = ["nether_wastes", "soul_sand_valley", "crimson_forest", "warped_forest", "basalt_deltas"];
// North is -z and east is +x.
const DIRECTIONS = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"];
const SAMPLE_TICKS = 5; // 20 ticks are one second

// Options > Mod Settings. Values are saved for you.
const tab = game.settings.registerTab({ id: "explorer", title: "Explorer HUD" });
const visible = tab.add({ type: "toggle", id: "visible", label: "Show the HUD", default: true, onChange: () => show() });
const showCoords = tab.add({ type: "toggle", id: "coords", label: "Coordinates", default: true });
const showBiome = tab.add({ type: "toggle", id: "biome", label: "Biome", default: true });
const showHeading = tab.add({ type: "toggle", id: "heading", label: "Heading and speed", default: true });
const showTop = tab.add({ type: "toggle", id: "top", label: "Height of the top block", default: true });
const corner = tab.add({
  type: "choice",
  id: "corner",
  label: "Corner",
  default: "top-left",
  options: [
    { value: "top-left", label: "Top left" },
    { value: "top-right", label: "Top right" },
    { value: "bottom-left", label: "Bottom left" },
    { value: "bottom-right", label: "Bottom right" },
  ],
  onChange: () => show(),
});
tab.add({ type: "button", id: "clear", label: "Clear the marker", onClick: () => saveMarker(null) });

// The HUD redraws by itself whenever `lines` changes.
const lines = ui.state(/** @type {string[]} */ ([]));
let hud = null;
let marker = /** @type {any} */ (storage.get("marker") ?? null); // saved per world
let lastPosition = null;

function show() {
  hud?.close();
  hud = null;
  if (!visible.get()) return;
  hud = ui.hud.show(
    () => ui.column({ padding: 4, spacing: 2, background: "#80000000" }, lines.value.map((line) => ui.text(line))),
    { anchor: /** @type {any} */ (corner.get()) },
  );
}

function saveMarker(value) {
  marker = value;
  if (value) storage.set("marker", value);
  else storage.delete("marker");
}

// Scripts cannot ask which dimension you are in, so this guesses from the biome.
function dimensionOf(biome) {
  if (!biome) return null;
  const name = biome.replace("minecraft:", "");
  if (NETHER.includes(name)) return "nether";
  if (name === "the_end" || name.startsWith("end_") || name === "small_end_islands") return "end";
  return "overworld";
}

function compass(dx, dz) {
  const eighths = Math.atan2(dx, -dz) / (Math.PI / 4);
  return DIRECTIONS[Math.round(eighths + 8) % 8];
}

function prettyName(id) {
  const words = id.replace("minecraft:", "").replaceAll("_", " ");
  return words.charAt(0).toUpperCase() + words.slice(1);
}

function describe(position, movedX, movedZ) {
  const x = Math.floor(position.x);
  const y = Math.floor(position.y);
  const z = Math.floor(position.z);
  const biome = world.getBiome(position);
  const dimension = dimensionOf(biome);
  const out = [];

  if (showCoords.get()) {
    out.push(`XYZ ${x} ${y} ${z}`);
    // One block in the Nether is eight in the Overworld: handy for linking portals.
    if (dimension === "overworld") out.push(`In the Nether: ${Math.floor(x / 8)} ${Math.floor(z / 8)}`);
    if (dimension === "nether") out.push(`In the Overworld: ${x * 8} ${z * 8}`);
  }
  if (showBiome.get() && biome) out.push(prettyName(biome));
  if (showHeading.get()) {
    const speed = (Math.hypot(movedX, movedZ) * 20) / SAMPLE_TICKS;
    out.push(speed > 0.5 ? `Heading ${compass(movedX, movedZ)}, ${speed.toFixed(1)} blocks/s` : "Standing still");
  }
  if (showTop.get() && dimension === "overworld") {
    const above = world.getHeight(x, z); // first free y above the column, null if not loaded
    if (above !== null && above - 1 > y + 1) out.push(`Top block: ${above - 1 - y} up`);
  }
  if (marker && marker.dimension === dimension) {
    const dx = marker.x - x; // whole blocks, to match the XYZ line
    const dz = marker.z - z;
    const rise = marker.y - y;
    const height = rise === 0 ? "" : `, ${Math.abs(rise)} ${rise > 0 ? "up" : "down"}`;
    out.push(`Marker: ${Math.round(Math.hypot(dx, dz))} blocks ${compass(dx, dz)}${height}`);
  }
  return out;
}

game.scheduler.every(SAMPLE_TICKS, () => {
  const position = game.players[0]?.position; // players[0] is you
  if (!position) return;
  const movedX = lastPosition ? position.x - lastPosition.x : 0;
  const movedZ = lastPosition ? position.z - lastPosition.z : 0;
  lastPosition = position;
  lines.value = describe(position, movedX, movedZ);
});

// Both keys can be changed under Options > Controls.
game.keybinds.register({
  id: "toggle",
  label: "Show or hide the HUD",
  category: "Explorer HUD",
  defaultKey: "H",
  onPress: () => visible.set(!visible.get()),
});

game.keybinds.register({
  id: "marker",
  label: "Set or clear the marker",
  category: "Explorer HUD",
  defaultKey: "M",
  onPress: () => {
    const me = game.players[0];
    const { x, y, z } = me.position;
    if (marker && Math.hypot(marker.x - x, marker.z - z) < 3) {
      saveMarker(null);
      me.sendMessage("Marker cleared.");
    } else {
      saveMarker({ x: Math.floor(x), y: Math.floor(y), z: Math.floor(z), dimension: dimensionOf(world.getBiome(me.position)) });
      me.sendMessage("Marker set here.");
    }
  },
});

show();
