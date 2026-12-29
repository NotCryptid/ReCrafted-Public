// Bedrock Touch Controls for Re:Crafted
// Lives in Documents/mods/bedrock-touch-controls on iOS (editable/removable in the Files app).
// Uses `touchInput`, `game.touch.*`, and the `ui.canvas` 2D HUD overlay API.

const DEFAULT_CONFIG = {
  layout: "joystick",   // "joystick" (modern Bedrock thumbstick) | "dpad"
  sensitivity: 0.45,    // camera look degrees-per-pixel multiplier
  buttonScale: 1.0,     // 0.75 - 1.5
  opacity: 0.55,        // 0.2 - 1.0
  forceShow: false,     // show even on non-touch desktop builds for testing
};

const cfg = { ...DEFAULT_CONFIG };

// Register mod settings tab so players can customize layout and sensitivity in-game.
if (game.settings && typeof game.settings.registerTab === "function") {
  const tab = game.settings.registerTab({ id: "touch_controls", title: "Touch Controls" });
  tab.add({
    id: "layout",
    type: "choice",
    label: "Control Layout",
    options: ["dpad", "joystick"],
    default: DEFAULT_CONFIG.layout,
    onChange: (v) => { cfg.layout = v; drawOverlay(); },
  });
  tab.add({
    id: "sensitivity",
    type: "slider",
    label: "Look Sensitivity",
    min: 0.1,
    max: 1.5,
    step: 0.05,
    default: DEFAULT_CONFIG.sensitivity,
    onChange: (v) => { cfg.sensitivity = v; },
  });
  tab.add({
    id: "buttonScale",
    type: "slider",
    label: "Button Scale",
    min: 0.75,
    max: 1.5,
    step: 0.05,
    default: DEFAULT_CONFIG.buttonScale,
    onChange: (v) => { cfg.buttonScale = v; drawOverlay(); },
  });
  tab.add({
    id: "opacity",
    type: "slider",
    label: "Button Opacity",
    min: 0.2,
    max: 1.0,
    step: 0.05,
    default: DEFAULT_CONFIG.opacity,
    onChange: (v) => { cfg.opacity = v; drawOverlay(); },
  });
  tab.add({
    id: "forceShow",
    type: "toggle",
    label: "Show on Desktop",
    default: DEFAULT_CONFIG.forceShow,
    onChange: (v) => { cfg.forceShow = v; drawOverlay(); },
  });
}

// Track active pointers independently so players can move, jump, mine, and look simultaneously.
const pointers = new Map(); // id -> { role, lastX, lastY, startX, startY, originX, originY }
let sneakToggled = false;
let sprintToggled = false;
let zoomFov = 0; // 0 = not zoomed (latched at the exact FOV when fingers lift)
let pinchStartDist = null;
let pinchStartFov = 70;
let joyKnob = null; // { ox, oy, x, y, r } when dragging joystick

const heldMove = { w: false, a: false, s: false, d: false };
const heldActions = { jump: false, attack: false, use: false };

function hexAlpha(rgbHex, alpha) {
  const a = Math.max(0, Math.min(255, Math.round(alpha * 255)))
    .toString(16)
    .padStart(2, "0");
  return `#${a}${rgbHex}`;
}

function active() {
  if (!game.touch) return false;
  if (!cfg.forceShow && !game.touch.isSupported()) return false;
  return game.touch.isInGameplay();
}

function setMoveKey(key, down) {
  if (heldMove[key] !== down) {
    heldMove[key] = down;
    game.touch.setKey(key, down);
  }
}

function clearMove() {
  setMoveKey("w", false);
  setMoveKey("a", false);
  setMoveKey("s", false);
  setMoveKey("d", false);
  if (autoSprinting) {
    autoSprinting = false;
    if (!sprintToggled) game.touch.setKey("sprint", false);
  }
  joyKnob = null;
}

function releaseAll() {
  clearMove();
  if (heldActions.jump) { heldActions.jump = false; game.touch.setKey("jump", false); }
  if (heldActions.attack) { heldActions.attack = false; game.touch.setButton(0, false); }
  if (heldActions.use) { heldActions.use = false; game.touch.setButton(1, false); }
  if (zoomFov > 0) {
    zoomFov = 0;
    if (typeof game.touch.setZoom === "function") game.touch.setZoom(0);
    else game.touch.setKey("zoom", false);
  }
  pinchStartDist = null;
  pointers.clear();
}

function computeZones(w, h) {
  const unit = Math.min(w, h) * 0.14 * cfg.buttonScale;
  const pad = unit * 0.42;
  const safeTop = Math.max(pad * 0.85, 16);
  const safeRight = Math.max(pad * 1.15, 22);
  const safeLeft = Math.max(pad * 1.15, 22);
  const safeBottom = Math.max(pad * 0.75, 12);

  // Thumbstick / D-pad anchored bottom-left inside safe area
  const dpadSize = unit * 2.05;
  const dpad = { x: safeLeft, y: h - safeBottom - dpadSize, w: dpadSize, h: dpadSize };

  // Right-side action buttons (all fully inside safe area)
  const btn = unit * 0.88;
  const gap = unit * 0.16;
  const rightCol = w - safeRight - btn;
  const sneak = { x: rightCol, y: h - safeBottom - btn, w: btn, h: btn };
  const jump = { x: rightCol, y: sneak.y - btn - gap, w: btn, h: btn };
  const use = { x: rightCol, y: jump.y - btn - gap, w: btn, h: btn };
  const attack = { x: rightCol - btn - gap, y: jump.y + btn * 0.15, w: btn, h: btn };
  const sprint = { x: dpad.x + dpad.w * 0.5 - btn * 0.42, y: dpad.y - btn * 0.82 - gap, w: btn * 0.84, h: btn * 0.72 };

  // Top-right utility buttons shifted inward clear of rounded corner and toasts
  const topBtn = unit * 0.62;
  const pause = { x: w - safeRight - topBtn - topBtn * 0.35, y: safeTop, w: topBtn, h: topBtn };
  const chat = { x: pause.x - topBtn - gap, y: safeTop, w: topBtn, h: topBtn };
  const perspective = { x: chat.x - topBtn - gap, y: safeTop, w: topBtn, h: topBtn };

  // Hotbar tap strip (9 slots along bottom center) + inventory "..." button on right edge
  const hotbarW = Math.min(w * 0.42, unit * 4.4);
  const hotbarH = Math.max(topBtn * 0.95, hotbarW / 9);
  const hotbar = { x: (w - hotbarW) * 0.5, y: h - hotbarH - safeBottom * 0.35, w: hotbarW, h: hotbarH };
  const inventory = { x: hotbar.x + hotbar.w + gap * 0.5, y: hotbar.y, w: hotbarH, h: hotbarH };

  return { dpad, jump, sneak, attack, use, sprint, pause, chat, perspective, hotbar, inventory };
}

function inside(rect, x, y) {
  return x >= rect.x && x <= rect.x + rect.w && y >= rect.y && y <= rect.y + rect.h;
}

function updateDpad(zone, x, y) {
  const nx = ((x - zone.x) / zone.w) * 2 - 1;
  const ny = ((y - zone.y) / zone.h) * 2 - 1;
  const dead = 0.28;
  setMoveKey("w", ny < -dead);
  setMoveKey("s", ny > dead);
  setMoveKey("a", nx < -dead);
  setMoveKey("d", nx > dead);
}

let autoSprinting = false;
function updateJoystick(originX, originY, x, y, radius) {
  const dx = x - originX;
  const dy = y - originY;
  const dead = radius * 0.22;
  const dist = Math.hypot(dx, dy);
  const clamped = dist > radius ? radius / dist : 1;
  joyKnob = { ox: originX, oy: originY, x: originX + dx * clamped, y: originY + dy * clamped, r: radius };
  const fwd = dy < -dead;
  setMoveKey("a", dx < -dead);
  setMoveKey("d", dx > dead);
  setMoveKey("w", fwd);
  setMoveKey("s", dy > dead);
  // Intuitive mobile auto-sprint: push joystick into the outer forward zone to sprint automatically.
  const wantAutoSprint = fwd && dist > radius * 0.72 && Math.abs(dx) < Math.abs(dy) * 0.9;
  if (wantAutoSprint && !autoSprinting) {
    autoSprinting = true;
    game.touch.setKey("sprint", true);
  } else if (!fwd && autoSprinting) {
    autoSprinting = false;
    if (!sprintToggled) game.touch.setKey("sprint", false);
  }
}

function classifyTouch(zones, x, y) {
  if (inside(zones.pause, x, y)) return "pause";
  if (inside(zones.chat, x, y)) return "chat";
  if (inside(zones.perspective, x, y)) return "perspective";
  if (inside(zones.inventory, x, y)) return "inventory";
  if (inside(zones.hotbar, x, y)) return "hotbar";
  if (inside(zones.jump, x, y)) return "jump";
  if (inside(zones.sneak, x, y)) return "sneak";
  if (inside(zones.attack, x, y)) return "attack";
  if (inside(zones.use, x, y)) return "use";
  if (inside(zones.sprint, x, y)) return "sprint";
  if (inside(zones.dpad, x, y)) return "move";
  return "look";
}

function isCenterSneak(zone, x, y) {
  const nx = ((x - zone.x) / zone.w) * 2 - 1;
  const ny = ((y - zone.y) / zone.h) * 2 - 1;
  return Math.abs(nx) < 0.34 && Math.abs(ny) < 0.34;
}

// Draw translucent Bedrock-style controls directly onto `ui.canvas`.
function drawOverlay() {
  if (typeof ui === "undefined" || !ui.canvas) return;
  if (!active()) {
    ui.canvas.clear("bedrock_touch");
    return;
  }

  const w = ui.canvas.getWidth();
  const h = ui.canvas.getHeight();
  if (w <= 0 || h <= 0) return;

  const z = computeZones(w, h);
  const bg = hexAlpha("1a1a1a", cfg.opacity * 0.72);
  const bgActive = hexAlpha("3a6ea5", Math.min(1, cfg.opacity + 0.25));
  const bd = hexAlpha("ffffff", Math.min(1, cfg.opacity + 0.2));
  const fg = hexAlpha("ffffff", Math.min(1, cfg.opacity + 0.35));

  function drawButton(rect, kind, pressed) {
    ui.canvas.roundedRect(rect.x, rect.y, rect.w, rect.h, Math.min(6, rect.h * 0.18), pressed ? bgActive : bg);
    ui.canvas.strokeRect(rect.x, rect.y, rect.w, rect.h, bd, 1);
    const cx = rect.x + rect.w * 0.5;
    const cy = rect.y + rect.h * 0.5;
    const s = Math.min(rect.w, rect.h) * 0.24;
    const sw = Math.max(1.2, Math.min(rect.w, rect.h) * 0.065);
    switch (kind) {
      case "sprint": // double forward chevron
        ui.canvas.line(cx - s * 0.55, cy + s * 0.55, cx, cy - s * 0.05, fg, sw);
        ui.canvas.line(cx, cy - s * 0.05, cx + s * 0.55, cy + s * 0.55, fg, sw);
        ui.canvas.line(cx - s * 0.55, cy + s * 0.05, cx, cy - s * 0.55, fg, sw);
        ui.canvas.line(cx, cy - s * 0.55, cx + s * 0.55, cy + s * 0.05, fg, sw);
        break;
      case "jump": // upward chevron
        ui.canvas.line(cx - s * 0.7, cy + s * 0.35, cx, cy - s * 0.45, fg, sw);
        ui.canvas.line(cx, cy - s * 0.45, cx + s * 0.7, cy + s * 0.35, fg, sw);
        break;
      case "sneak": // downward chevron
        ui.canvas.line(cx - s * 0.7, cy - s * 0.35, cx, cy + s * 0.45, fg, sw);
        ui.canvas.line(cx, cy + s * 0.45, cx + s * 0.7, cy - s * 0.35, fg, sw);
        break;
      case "attack": // diagonal sword / pick slash + small hilt
        ui.canvas.line(cx - s * 0.65, cy + s * 0.65, cx + s * 0.65, cy - s * 0.65, fg, sw);
        ui.canvas.line(cx - s * 0.55, cy + s * 0.15, cx - s * 0.15, cy + s * 0.55, fg, sw);
        break;
      case "use": // clean isometric 3D block outline
        ui.canvas.line(cx, cy - s * 0.78, cx + s * 0.70, cy - s * 0.36, fg, sw);
        ui.canvas.line(cx + s * 0.70, cy - s * 0.36, cx + s * 0.70, cy + s * 0.42, fg, sw);
        ui.canvas.line(cx + s * 0.70, cy + s * 0.42, cx, cy + s * 0.80, fg, sw);
        ui.canvas.line(cx, cy + s * 0.80, cx - s * 0.70, cy + s * 0.42, fg, sw);
        ui.canvas.line(cx - s * 0.70, cy + s * 0.42, cx - s * 0.70, cy - s * 0.36, fg, sw);
        ui.canvas.line(cx - s * 0.70, cy - s * 0.36, cx, cy - s * 0.78, fg, sw);
        ui.canvas.line(cx - s * 0.70, cy - s * 0.36, cx, cy + s * 0.04, fg, sw);
        ui.canvas.line(cx + s * 0.70, cy - s * 0.36, cx, cy + s * 0.04, fg, sw);
        ui.canvas.line(cx, cy + s * 0.04, cx, cy + s * 0.80, fg, sw);
        break;
      case "pause": // two vertical bars
        ui.canvas.rect(cx - s * 0.55, cy - s * 0.6, s * 0.35, s * 1.2, fg);
        ui.canvas.rect(cx + s * 0.2, cy - s * 0.6, s * 0.35, s * 1.2, fg);
        break;
      case "chat": // speech bubble
        ui.canvas.roundedRect(cx - s * 0.75, cy - s * 0.55, s * 1.5, s * 0.95, 2, hexAlpha("ffffff", 0.0));
        ui.canvas.strokeRect(cx - s * 0.75, cy - s * 0.55, s * 1.5, s * 0.95, fg, sw);
        ui.canvas.line(cx - s * 0.3, cy + s * 0.4, cx - s * 0.5, cy + s * 0.75, fg, sw);
        break;
      case "cam": // classic camera body + viewfinder bump + lens
        ui.canvas.strokeRect(cx - s * 0.78, cy - s * 0.38, s * 1.56, s * 0.98, fg, sw);
        ui.canvas.line(cx - s * 0.30, cy - s * 0.38, cx - s * 0.16, cy - s * 0.64, fg, sw);
        ui.canvas.line(cx - s * 0.16, cy - s * 0.64, cx + s * 0.22, cy - s * 0.64, fg, sw);
        ui.canvas.line(cx + s * 0.22, cy - s * 0.64, cx + s * 0.34, cy - s * 0.38, fg, sw);
        ui.canvas.strokeCircle(cx, cy + s * 0.11, s * 0.30, fg, sw);
        break;
      case "inv": // 3 horizontal dots
        ui.canvas.circle(cx - s * 0.65, cy, s * 0.22, fg);
        ui.canvas.circle(cx, cy, s * 0.22, fg);
        ui.canvas.circle(cx + s * 0.65, cy, s * 0.22, fg);
        break;
      default:
        ui.canvas.text(kind, cx, cy - 4, fg, { align: "center", shadow: true });
        break;
    }
  }

  ui.canvas.begin("bedrock_touch");

  if (cfg.layout === "dpad") {
    const cw = z.dpad.w / 3;
    const ch = z.dpad.h / 3;
    drawButton({ x: z.dpad.x + cw, y: z.dpad.y, w: cw, h: ch }, "^", heldMove.w);
    drawButton({ x: z.dpad.x + cw, y: z.dpad.y + ch * 2, w: cw, h: ch }, "v", heldMove.s);
    drawButton({ x: z.dpad.x, y: z.dpad.y + ch, w: cw, h: ch }, "<", heldMove.a);
    drawButton({ x: z.dpad.x + cw * 2, y: z.dpad.y + ch, w: cw, h: ch }, ">", heldMove.d);
    drawButton({ x: z.dpad.x + cw, y: z.dpad.y + ch, w: cw, h: ch }, sneakToggled ? "*" : "o", sneakToggled);
  } else {
    const cx = joyKnob ? joyKnob.ox : z.dpad.x + z.dpad.w * 0.5;
    const cy = joyKnob ? joyKnob.oy : z.dpad.y + z.dpad.h * 0.5;
    const r = z.dpad.w * 0.42;
    const kx = joyKnob ? joyKnob.x : cx;
    const ky = joyKnob ? joyKnob.y : cy;
    ui.canvas.circle(cx, cy, r, bg);
    ui.canvas.strokeCircle(cx, cy, r, bd, 1.5);
    ui.canvas.circle(kx, ky, r * 0.42, joyKnob ? bgActive : fg);
  }

  drawButton(z.sprint, "sprint", sprintToggled || autoSprinting);
  drawButton(z.jump, "jump", heldActions.jump);
  drawButton(z.sneak, "sneak", sneakToggled);
  drawButton(z.attack, "attack", heldActions.attack);
  drawButton(z.use, "use", heldActions.use);
  drawButton(z.pause, "pause", false);
  drawButton(z.chat, "chat", false);
  drawButton(z.perspective, "cam", false);
  drawButton(z.inventory, "inv", false);

  ui.canvas.end();
}

function lookPointers() {
  const list = [];
  for (const p of pointers.values()) {
    if (p.role === "look") list.push(p);
  }
  return list;
}

function getBaseFov() {
  if (typeof game.touch.getFov === "function") {
    const f = game.touch.getFov();
    if (f >= 30 && f <= 130) return f;
  }
  return 70;
}

function updatePinchZoom() {
  const lp = lookPointers();
  if (lp.length < 2) {
    pinchStartDist = null;
    return false;
  }
  const baseFov = getBaseFov();
  const dist = Math.hypot(lp[1].lastX - lp[0].lastX, lp[1].lastY - lp[0].lastY);
  if (pinchStartDist === null) {
    pinchStartDist = Math.max(10, dist);
    pinchStartFov = zoomFov > 0 ? zoomFov : baseFov;
    return true;
  }
  // Spread fingers apart -> smaller FOV (zoom in). Pinch together -> larger FOV (zoom out).
  const ratio = dist / Math.max(10, pinchStartDist);
  const nextFov = Math.max(8, Math.min(baseFov, pinchStartFov / Math.max(0.2, ratio)));
  if (nextFov >= baseFov - 1.5) {
    zoomFov = 0;
    if (typeof game.touch.setZoom === "function") game.touch.setZoom(0);
    else game.touch.setKey("zoom", false);
  } else {
    zoomFov = nextFov;
    if (typeof game.touch.setZoom === "function") game.touch.setZoom(zoomFov);
    else game.touch.setKey("zoom", true);
  }
  return true;
}

// Subscribe on the cancellable event bus (`events.on`) — required for `touchInput`.
const onTouch = (typeof events !== "undefined" && typeof events.on === "function")
  ? (fn) => events.on("touchInput", fn)
  : (fn) => game.on("touchInput", fn);

onTouch((ev) => {
  if (!active()) {
    if (pointers.size > 0) releaseAll();
    drawOverlay();
    return;
  }

  // Map backing-pixel touch coordinates directly into `ui.canvas` logical coordinates
  // so hitboxes match drawn buttons pixel-for-pixel regardless of iOS Retina or GUI scale.
  const cw = typeof ui !== "undefined" && ui.canvas && ui.canvas.getWidth() > 0 ? ui.canvas.getWidth() : ev.width;
  const ch = typeof ui !== "undefined" && ui.canvas && ui.canvas.getHeight() > 0 ? ui.canvas.getHeight() : ev.height;
  const tx = (ev.x / Math.max(1, ev.width)) * cw;
  const ty = (ev.y / Math.max(1, ev.height)) * ch;
  const zones = computeZones(cw, ch);

  if (ev.phase === "began") {
    const role = classifyTouch(zones, tx, ty);
    const info = {
      role,
      lastX: ev.x,
      lastY: ev.y,
      originX: zones.dpad.x + zones.dpad.w * 0.5,
      originY: zones.dpad.y + zones.dpad.h * 0.5,
    };
    pointers.set(ev.id, info);

    switch (role) {
      case "pause": game.touch.tapKey("pause"); break;
      case "chat": game.touch.tapKey("chat"); break;
      case "perspective": game.touch.tapKey("f5"); break;
      case "inventory": game.touch.tapKey("inventory"); break;
      case "hotbar": {
        const slot = Math.max(0, Math.min(8, Math.floor(((tx - zones.hotbar.x) / zones.hotbar.w) * 9)));
        game.touch.selectHotbar(slot);
        break;
      }
      case "jump":
        heldActions.jump = true;
        game.touch.setKey("jump", true);
        break;
      case "sneak":
        sneakToggled = true;
        game.touch.setKey("sneak", true);
        break;
      case "attack":
        heldActions.attack = true;
        game.touch.setButton(0, true);
        break;
      case "use":
        heldActions.use = true;
        game.touch.setButton(1, true);
        break;
      case "sprint":
        sprintToggled = !sprintToggled;
        game.touch.setKey("sprint", sprintToggled);
        break;
      case "move":
        if (cfg.layout === "dpad" && isCenterSneak(zones.dpad, tx, ty)) {
          sneakToggled = !sneakToggled;
          game.touch.setKey("sneak", sneakToggled);
        } else if (cfg.layout === "dpad") {
          updateDpad(zones.dpad, tx, ty);
        } else {
          info.originX = tx;
          info.originY = ty;
          updateJoystick(info.originX, info.originY, tx, ty, zones.dpad.w * 0.42);
        }
        break;
      case "look": {
        const lp = lookPointers();
        if (lp.length >= 2) {
          pinchStartDist = Math.max(10, Math.hypot(lp[1].lastX - lp[0].lastX, lp[1].lastY - lp[0].lastY));
          pinchStartFov = zoomFov > 0 ? zoomFov : getBaseFov();
        }
        break;
      }
    }
    drawOverlay();
    ev.cancel();
    return;
  }

  const info = pointers.get(ev.id);
  if (!info) return;

  if (ev.phase === "moved") {
    const dx = ev.x - info.lastX;
    const dy = ev.y - info.lastY;
    info.lastX = ev.x;
    info.lastY = ev.y;

    if (info.role === "move") {
      if (cfg.layout === "dpad") {
        updateDpad(zones.dpad, tx, ty);
      } else {
        updateJoystick(info.originX, info.originY, tx, ty, zones.dpad.w * 0.42);
      }
      drawOverlay();
    } else if (info.role === "look") {
      // Two fingers in the look area perform pinch-to-zoom without jerking the camera.
      if (!updatePinchZoom()) {
        game.touch.look(dx * cfg.sensitivity, dy * cfg.sensitivity);
      }
    }
    ev.cancel();
    return;
  }

  if (ev.phase === "ended" || ev.phase === "cancelled") {
    pointers.delete(ev.id);
    if (lookPointers().length < 2) {
      // Keep zoomFov latched at the user's chosen zoom level when fingers lift.
      pinchStartDist = null;
    }
    if (info.role === "move") {
      clearMove();
    } else if (info.role === "jump") {
      heldActions.jump = false;
      game.touch.setKey("jump", false);
    } else if (info.role === "sneak") {
      sneakToggled = false;
      game.touch.setKey("sneak", false);
    } else if (info.role === "attack") {
      heldActions.attack = false;
      game.touch.setButton(0, false);
    } else if (info.role === "use") {
      heldActions.use = false;
      game.touch.setButton(1, false);
    }
    drawOverlay();
    ev.cancel();
  }
});

// Keep the overlay in sync with gameplay entry/exit and screen resizes.
game.on("tick", () => {
  drawOverlay();
});
drawOverlay();

export function onUnload() {
  releaseAll();
  if (typeof ui !== "undefined" && ui.canvas) {
    ui.canvas.remove("bedrock_touch");
  }
}
