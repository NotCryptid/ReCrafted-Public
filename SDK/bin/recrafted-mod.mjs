#!/usr/bin/env node
// Zero-dependency Re:Crafted Mod SDK CLI (macOS, Windows, Linux): create, check, test, package and install mods.
// Run `recrafted-mod help` for the commands.

import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const sdkRoot = path.resolve(__dirname, "..");

function defaultModsDir() {
  if (process.env.RECRAFTED_CONFIG) {
    return path.join(process.env.RECRAFTED_CONFIG, "mods");
  }
  if (process.platform === "darwin") {
    return path.join(os.homedir(), "Library", "Application Support", "ReCrafted", "mods");
  }
  if (process.platform === "win32") {
    const appData = process.env.APPDATA || path.join(os.homedir(), "AppData", "Roaming");
    return path.join(appData, ".ReCrafted", "mods");
  }
  return path.join(os.homedir(), ".config", ".ReCrafted", "mods");
}

// Mirrors Sources/RCModAPI/Manifest.swift. Keep in sync.
const SUPPORTED_API_VERSION = 1;
const PERMISSIONS = new Set([
  "world.write", "player.write", "structures", "render", "registries", "commands", "network", "worldgen", "events",
]);

function isValidModID(id) {
  if (typeof id !== "string") return false;
  const parts = id.split(".");
  return parts.length >= 2 && parts.every((p) => p.length > 0) && /^[a-z0-9._]+$/.test(id);
}

/// "my-mod" -> "com.example.my_mod"; valid reverse-DNS ids pass through unchanged.
function deriveModID(raw) {
  if (isValidModID(raw)) return raw;
  const cleaned = raw
    .toLowerCase()
    .replace(/[^a-z0-9._]+/g, "_")
    .split(".")
    .map((seg) => seg.replace(/^_+|_+$/g, ""))
    .filter((seg) => seg.length > 0)
    .join(".");
  if (!cleaned) return null;
  const id = cleaned.includes(".") ? cleaned : `com.example.${cleaned}`;
  return isValidModID(id) ? id : null;
}

const BASE_MODES = ["survival", "hardcore", "creative", "adventure", "spectator"];
const BASE_TYPES = ["default", "superflat", "large_biomes", "amplified", "single_biome", "flat_all_dimensions", "caves", "floating_islands", "debug", "demo_hills"];
const BIOME_TYPES = ["superflat", "single_biome", "caves", "floating_islands"];
const LOCKABLE = ["gameMode", "worldType", "difficulty", "allowCommands", "seed", "structures", "bonusChest", "borderSize", "gameRules"];
const GAME_OPTION_TYPES = ["toggle", "slider", "number", "choice", "text", "header"];

/// Problems with an icon. Mirrors Sources/RCModAPI/ModIcon.swift.
function validateIcon(icon, at, limit, dir, errs) {
  if (icon === undefined || icon === null) return;
  const file = (p) => {
    const norm = String(p).replace(/\\/g, "/");
    if (norm.split("/").includes("..") || norm.startsWith("/") || norm.includes(":")) errs.push(`${at} must name a file inside the mod, got '${p}'`);
    else if (dir && !fs.existsSync(path.join(dir, norm))) errs.push(`${at}: '${p}' does not exist`);
  };
  if (typeof icon === "string") { if (/\.(png|nbt)$/i.test(icon)) file(icon); else if (!icon) errs.push(`${at} is empty`); return; }
  if (typeof icon !== "object" || Array.isArray(icon)) { errs.push(`${at} must be an item id, a .png or .nbt path, or an object`); return; }
  if (icon.turn !== undefined && ![0, 1, 2, 3].includes(icon.turn)) errs.push(`${at}.turn must be 0, 1, 2 or 3`);
  if (icon.image !== undefined) { if (/\.png$/i.test(icon.image)) file(icon.image); else errs.push(`${at}.image must be a .png file`); return; }
  if (icon.structure !== undefined) { if (/\.nbt$/i.test(icon.structure)) file(icon.structure); else errs.push(`${at}.structure must be a .nbt file`); return; }
  if (Array.isArray(icon.layers)) {
    const key = icon.key ?? {};
    if (icon.layers.length > limit) errs.push(`${at} has ${icon.layers.length} layers; the limit here is ${limit}`);
    icon.layers.forEach((rows, y) => {
      if (!Array.isArray(rows) || rows.length > limit) return errs.push(`${at}.layers[${y}] must be a list of at most ${limit} rows`);
      rows.forEach((row, z) => {
        if (typeof row !== "string" || [...row].length > limit) return errs.push(`${at}.layers[${y}][${z}] must be a string of at most ${limit} characters`);
        for (const c of row) if (c !== " " && c !== "." && typeof key[c] !== "string") { errs.push(`${at}.layers[${y}][${z}] uses '${c}', which key does not name`); break; }
      });
    });
    return;
  }
  if (Array.isArray(icon.build)) {
    icon.build.forEach((step, i) => {
      const parts = String(step).split(" ").filter(Boolean), nums = parts.slice(0, -1).map(Number);
      if ((nums.length !== 3 && nums.length !== 6) || !nums.every((n) => Number.isInteger(n) && n >= 0 && n < limit)) {
        errs.push(`${at}.build[${i}] must be "x y z block" or "x y z x y z block" with coordinates from 0 to ${limit - 1}`);
      }
    });
    return;
  }
  errs.push(`${at} needs image, structure, layers or build`);
}

const BIOME_COLORS = ["sky", "fog", "water", "waterFog", "grass", "foliage"];
const TERRAIN_KEYS = ["shape", "height", "variation", "scale", "seaLevel", "stone", "fluid", "bedrock", "caves", "biomes", "biomeSize", "structures", "ores"];

function checkKeys(o, keys, at, errs) {
  if (o === null || typeof o !== "object" || Array.isArray(o)) { errs.push(`${at} must be an object`); return false; }
  for (const k of Object.keys(o)) if (!keys.includes(k)) errs.push(`${at} has no setting '${k}'; known: ${keys.join(", ")}`);
  return true;
}
function checkNumbers(o, ranges, at, errs) {
  for (const [key, [lo, hi, fraction]] of Object.entries(ranges)) {
    const v = o[key];
    if (v !== undefined && v !== null && (typeof v !== "number" || v < lo || v > hi || (!fraction && !Number.isInteger(v)))) {
      errs.push(`${at}.${key} must be ${fraction ? "a number" : "a whole number"} from ${lo} to ${hi}`);
    }
  }
}

/// Problems with `worldgen`. Mirrors Sources/RCModAPI/ModWorldgen.swift.
function validateWorldgen(m, dir, errs) {
  const w = m.worldgen;
  if (w === undefined || !checkKeys(w, ["biomes", "ores", "structures"], "worldgen", errs)) return;
  if (!(m.permissions ?? []).includes("worldgen")) errs.push('worldgen content needs the "worldgen" permission');
  const own = [String(m.modID).split(".").pop(), m.modID];
  const each = (key, keys, check) => {
    if (w[key] === undefined) return;
    if (!Array.isArray(w[key]) || w[key].length > 64) return errs.push(`worldgen.${key} must be a list of at most 64 entries`);
    const seen = new Set();
    w[key].forEach((e, i) => {
      const at = `worldgen.${key}[${i}]`;
      if (!checkKeys(e, keys, at, errs)) return;
      const parts = String(e.id ?? "").split(":");
      if (parts.length !== 2 || !own.includes(parts[0]) || !/^[a-z0-9_-]{1,64}$/.test(parts[1])) errs.push(`${at}.id must be "${own[0]}:name", got ${JSON.stringify(e.id)}`);
      if (seen.has(e.id)) errs.push(`${at}.id '${e.id}' is already used`);
      seen.add(e.id);
      check(e, at);
    });
  };
  each("biomes", ["id", "like", "replaces", "coverage", "size", "temperature", "downfall", "colors", "surface", "plants", "height", "variation"], (e, at) => {
    checkNumbers(e, { coverage: [0, 1, true], size: [16, 4096], temperature: [-2, 2, true], downfall: [0, 1, true], height: [-32, 256], variation: [0, 128] }, at, errs);
    if (e.colors !== undefined && checkKeys(e.colors, BIOME_COLORS, `${at}.colors`, errs)) {
      for (const [k, v] of Object.entries(e.colors)) if (!/^#[0-9a-fA-F]{6}$/.test(v)) errs.push(`${at}.colors.${k} must be "#rrggbb"`);
    }
    if (e.surface !== undefined) checkKeys(e.surface, ["top", "under", "depth"], `${at}.surface`, errs);
    (e.plants ?? []).forEach((p, k) => { if (!p?.block) errs.push(`${at}.plants[${k}]: missing 'block'`); });
  });
  each("ores", ["id", "block", "deepslateBlock", "size", "veinsPerChunk", "minY", "maxY", "distribution", "biomes", "replace", "regularWorlds"], (e, at) => {
    if (typeof e.block !== "string" || !e.block) errs.push(`${at}.block must be a block id`);
    checkNumbers(e, { size: [1, 64], veinsPerChunk: [1, 128], minY: [-2032, 2031], maxY: [-2032, 2031] }, at, errs);
    if ((e.minY ?? -64) > (e.maxY ?? 64)) errs.push(`${at}.minY is above maxY`);
    if (e.distribution !== undefined && !["uniform", "triangle"].includes(e.distribution)) errs.push(`${at}.distribution must be "uniform" or "triangle"`);
  });
  each("structures", ["id", "file", "blocks", "biomes", "spacing", "separation", "chance", "placement", "offsetY", "minY", "maxY", "clear", "regularWorlds"], (e, at) => {
    if ((e.file === undefined) === (e.blocks === undefined)) errs.push(`${at} needs one of "file" or "blocks"`);
    else if (e.file !== undefined) {
      if (!/\.nbt$/i.test(e.file)) errs.push(`${at}.file must be a .nbt file`);
      else validateIcon({ structure: e.file }, `${at}.file`, 48, dir, errs);
    } else validateIcon(e.blocks, `${at}.blocks`, 48, dir, errs);
    checkNumbers(e, { spacing: [1, 512], separation: [0, 511], chance: [0, 1, true], offsetY: [-64, 64], minY: [-2032, 2031], maxY: [-2032, 2031] }, at, errs);
    const spacing = e.spacing ?? 24;
    if ((e.separation ?? Math.min(8, spacing - 1)) >= spacing) errs.push(`${at}.separation must be less than spacing`);
    if ((e.minY ?? -40) > (e.maxY ?? 40)) errs.push(`${at}.minY is above maxY`);
    if (e.placement !== undefined && !["surface", "underground", "ocean_floor"].includes(e.placement)) errs.push(`${at}.placement must be "surface", "underground" or "ocean_floor"`);
  });
}

/// Problems with a world type's `generator`.
function validateTerrain(e, at, errs) {
  for (const k of ["layers", "biome", "structures"]) if (e[k] !== undefined) errs.push(`${at}.${k} does not apply to a type with its own generator`);
  const g = e.generator;
  if (!checkKeys(g, TERRAIN_KEYS, `${at}.generator`, errs)) return;
  if (g.shape !== undefined && !["hills", "flat", "islands"].includes(g.shape)) errs.push(`${at}.generator.shape must be "hills", "flat" or "islands"`);
  checkNumbers(g, { height: [-32, 256], variation: [0, 128], scale: [16, 2048], seaLevel: [-64, 256], biomeSize: [16, 4096] }, `${at}.generator`, errs);
}

/// Problems with `games`, `gameModes` and `worldTypes`. Mirrors Sources/RCModAPI/ModGames.swift.
function validateGames(m, dir, errs) {
  const validID = (s) => typeof s === "string" && /^[a-z0-9_-]{1,64}$/.test(s);
  const list = (owner, key, at) => {
    if (owner[key] === undefined) return undefined;
    if (!Array.isArray(owner[key])) { errs.push(`'${at}${key}' must be an array`); return []; }
    return owner[key];
  };
  const options = (owner, at) => (list(owner, "options", `${at}.`) ?? []).forEach((o, k) => {
    if (!GAME_OPTION_TYPES.includes(o?.type)) errs.push(`${at}.options[${k}].type must be one of ${GAME_OPTION_TYPES.join(", ")}`);
    else if (o.type !== "header" && !o.id) errs.push(`${at}.options[${k}]: missing 'id'`);
  });
  const bases = new Map();   // world types of this mod -> the built-in behind them
  const baseOf = (id) => bases.get(id) ?? id;
  const customize = (c, at, base) => {
    if (c === undefined || c === null || c === false) return;
    const biome = BIOME_TYPES.includes(base);
    if (c === true) { if (!biome) errs.push(`${at}: the ${base} base has nothing to customize; give it "options"`); return; }
    if (typeof c !== "object" || Array.isArray(c)) { errs.push(`${at} must be true, false or an object`); return; }
    if (c.layers && base !== "superflat") errs.push(`${at}.layers needs the superflat base`);
    if (c.biome && !biome && !(Array.isArray(c.biome) && c.biome.length === 0)) errs.push(`${at}.biome needs one of these bases: ${BIOME_TYPES.join(", ")}`);
    if (Array.isArray(c.biome) && !c.biome.every((b) => typeof b === "string" && b)) errs.push(`${at}.biome must be true or a list of biome ids`);
    options(c, at);
  };
  const entry = (e, at, known, top, isType) => {
    if (!top && typeof e === "string") { if (!known.has(e)) errs.push(`${at}: unknown id '${e}'`); return e; }
    if (e === null || typeof e !== "object" || Array.isArray(e)) { errs.push(`${at} must be an object`); return undefined; }
    if (!known.has(e.base)) errs.push(`${at}.base must be one of ${[...known].join(", ")}`);
    if (top) for (const k of ["id", "name"]) if (!e[k]) errs.push(`${at}: missing '${k}'`);
    if (e.id !== undefined && !validID(e.id)) errs.push(`${at}.id must be lowercase letters, digits, '_' or '-'`);
    validateIcon(e.icon, `${at}.icon`, 2, dir, errs);
    if (isType) {
      if (e.nether !== undefined && e.nether !== null && !["void", "normal"].includes(e.nether)) errs.push(`${at}.nether must be "void" or "normal"`);
      const generates = e.generator !== undefined && e.generator !== null;
      if (generates) {
        validateTerrain(e, at, errs);
        if (!(m.permissions ?? []).includes("worldgen")) errs.push(`${at}.generator needs the "worldgen" permission`);
      }
      const base = generates ? "custom" : baseOf(e.base);
      bases.set(e.id ?? e.base, base);
      customize(e.customize, `${at}.customize`, base);
    }
    return e.id ?? e.base;
  };
  const known = { gameModes: new Set(BASE_MODES), worldTypes: new Set(BASE_TYPES) };
  for (const key of ["gameModes", "worldTypes"]) {
    (list(m, key, "") ?? []).forEach((e, i) => {
      const id = entry(e, `${key}[${i}]`, known[key], true, key === "worldTypes");
      if (id !== undefined && known[key].has(id)) errs.push(`${key}[${i}]: the id '${id}' is already used`);
      known[key].add(id);
    });
  }
  const ids = new Set();
  (list(m, "games", "") ?? []).forEach((g, i) => {
    const at = `games[${i}]`;
    if (g === null || typeof g !== "object" || Array.isArray(g)) return errs.push(`${at} must be an object`);
    if (!validID(g.id)) errs.push(`${at}.id must be lowercase letters, digits, '_' or '-'`);
    if (typeof g.name !== "string" || !g.name) errs.push(`${at}: missing 'name'`);
    if (ids.has(g.id)) errs.push(`duplicate game id '${g.id}'`);
    ids.add(g.id);
    validateIcon(g.icon, `${at}.icon`, 8, dir, errs);
    for (const key of ["gameModes", "worldTypes"]) {
      const all = list(g, key, `${at}.`);
      if (all === undefined) continue;
      if (all.length === 0) errs.push(`${at}.${key} needs at least one entry`);
      const seen = new Set();
      all.forEach((e, k) => {
        const id = entry(e, `${at}.${key}[${k}]`, known[key], false, key === "worldTypes");
        if (id !== undefined && seen.has(id)) errs.push(`${at}.${key} has two entries with the id '${id}'`);
        seen.add(id);
      });
    }
    const locked = g.world?.locked;
    if (locked !== undefined && typeof locked !== "boolean" && !(Array.isArray(locked) && locked.every((l) => LOCKABLE.includes(l)))) {
      errs.push(`${at}.world.locked takes true or a list of ${LOCKABLE.join(", ")}`);
    }
    options(g, at);
  });
}

/// Returns a list of problems with a parsed mod.json (empty when valid), like ModManifest.init(json:).
function validateManifest(m, dir) {
  const errs = [];
  if (m === null || typeof m !== "object" || Array.isArray(m)) return ["mod.json must be a JSON object"];
  const nonEmpty = (v) => typeof v === "string" && v.length > 0;
  if (!nonEmpty(m.modID)) errs.push("missing 'modID'");
  else if (!isValidModID(m.modID)) errs.push(`modID must be reverse-DNS lowercase (e.g. com.example.my_mod), got '${m.modID}'`);
  if (!nonEmpty(m.name)) errs.push("missing 'name'");
  if (!nonEmpty(m.version)) errs.push("missing 'version'");
  if ("entrypoint" in m) errs.push("'entrypoint' is not a manifest field; use 'main'");
  if (m.apiVersion !== undefined) {
    if (!Number.isInteger(m.apiVersion) || m.apiVersion < 1) errs.push("apiVersion must be a positive integer");
    else if (m.apiVersion > SUPPORTED_API_VERSION) {
      errs.push(`apiVersion ${m.apiVersion} is newer than this SDK supports (${SUPPORTED_API_VERSION})`);
    }
  }
  // `main` is a path (runs on both sides) or { common, client, server }; "main.client" / "main.server" / "main.common" also work.
  const entries = { common: undefined, client: undefined, server: undefined };
  if (m.main !== undefined) {
    if (m.main !== null && typeof m.main === "object" && !Array.isArray(m.main)) {
      for (const side of Object.keys(entries)) entries[side] = m.main[side];
      for (const k of Object.keys(m.main)) if (!(k in entries)) errs.push(`main.${k} is not a side (use common, client or server)`);
    } else entries.common = m.main;
  }
  for (const side of Object.keys(entries)) if (m[`main.${side}`] !== undefined) entries[side] = m[`main.${side}`];
  for (const [side, value] of Object.entries(entries)) {
    if (value === undefined) continue;
    const key = side === "common" ? "main" : `main.${side}`;
    if (!nonEmpty(value)) errs.push(`'${key}' must be a non-empty string`);
    else if (value.includes("..") || value.startsWith("/") || value.includes(":")) errs.push(`${key} must be a path inside the archive`);
    else if (dir && !fs.existsSync(path.join(dir, value))) errs.push(`${key} '${value}' does not exist`);
  }
  const mainDefined = entries.common !== undefined || entries.server !== undefined;
  for (const key of ["requires", "loadAfter"]) {
    if (m[key] !== undefined && (!Array.isArray(m[key]) || !m[key].every(nonEmpty))) {
      errs.push(`'${key}' must be an array of nonempty ids`);
    }
  }
  if (m.permissions !== undefined) {
    if (!Array.isArray(m.permissions)) errs.push("'permissions' must be an array");
    else for (const p of m.permissions) if (!PERMISSIONS.has(p)) errs.push(`unknown permission ${JSON.stringify(p)}`);
  }
  if (m.minigames !== undefined) {
    if (!Array.isArray(m.minigames)) errs.push("'minigames' must be an array");
    else {
      m.minigames.forEach((g, i) => {
        const at = `minigames[${i}]`;
        if (g === null || typeof g !== "object") return errs.push(`${at} must be an object`);
        for (const k of ["id", "displayName", "entryFunction"]) if (!nonEmpty(g[k])) errs.push(`${at}: missing '${k}'`);
        const minP = g.minPlayers ?? 1, maxP = g.maxPlayers ?? 1;
        if (!Number.isInteger(minP) || !Number.isInteger(maxP) || minP < 1 || maxP < minP) {
          errs.push(`${at}: players ${minP}...${maxP} invalid`);
        }
      });
      if (m.minigames.length > 0 && !mainDefined) errs.push("'main' (or 'main.server') is required when minigames are declared");
    }
  }
  validateGames(m, dir, errs);
  validateWorldgen(m, dir, errs);
  if (m.packs !== undefined) {
    if (!Array.isArray(m.packs)) errs.push("'packs' must be an array");
    else {
      const seen = new Set();
      m.packs.forEach((p, i) => {
        const at = `packs[${i}]`;
        if (p === null || typeof p !== "object" || Array.isArray(p)) return errs.push(`${at} must be an object`);
        if (p.type !== "resource" && p.type !== "shader") errs.push(`${at}.type must be "resource" or "shader"`);
        let id = p.id;
        if (!nonEmpty(p.path)) errs.push(`${at}: missing 'path'`);
        else {
          const norm = p.path.replace(/\\/g, "/");
          if (norm.split("/").includes("..") || norm.startsWith("/") || norm.includes(":")) {
            errs.push(`${at}.path must be a path inside the archive, got '${p.path}'`);
          } else if (dir && !fs.existsSync(path.join(dir, norm))) {
            errs.push(`${at}.path '${p.path}' does not exist`);
          } else if (!nonEmpty(id)) {
            id = norm.split("/").filter(Boolean).pop().replace(/\.zip$/i, "").toLowerCase().replace(/[^a-z0-9_.-]/g, "_");
          }
        }
        if (nonEmpty(id)) {
          if (!/^[a-z0-9_.-]+$/.test(id)) errs.push(`${at}.id must be lowercase letters, digits, '_', '-' or '.', got '${id}'`);
          else if (seen.has(id)) errs.push(`duplicate pack id '${id}'`);
          else seen.add(id);
        }
        if (p.mode !== undefined && p.mode !== "required" && p.mode !== "optional") errs.push(`${at}.mode must be "required" or "optional"`);
        if (p.description !== undefined && typeof p.description !== "string") errs.push(`${at}.description must be a string`);
      });
    }
  }
  return errs;
}

const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

const PACK_SKIP_DIRS = new Set([".git", "node_modules"]);
const PACK_SKIP_FILES = new Set([".DS_Store", "Thumbs.db"]);

/// Relative posix paths of every file under `dir`, skipping .git, node_modules and OS junk.
function listPackFiles(dir, outPath, rel = "") {
  const out = [];
  for (const ent of fs.readdirSync(path.join(dir, rel), { withFileTypes: true })) {
    const r = rel ? `${rel}/${ent.name}` : ent.name;
    if (ent.isDirectory()) {
      if (!PACK_SKIP_DIRS.has(ent.name)) out.push(...listPackFiles(dir, outPath, r));
    } else if (ent.isFile() && !PACK_SKIP_FILES.has(ent.name) && !/\.rcmod$/i.test(ent.name) && path.resolve(dir, r) !== outPath) {
      out.push(r);
    }
  }
  return out.sort();
}

/// Writes a plain deflate zip in pure node: no zip/PowerShell dependency, no shell quoting,
/// forward-slash entry names (Windows PowerShell's Compress-Archive emits backslashes).
function writeZip(dir, files, outPath) {
  const chunks = [];
  const central = [];
  let offset = 0;
  for (const rel of files) {
    const data = fs.readFileSync(path.join(dir, rel));
    const name = Buffer.from(rel, "utf8");
    const comp = zlib.deflateRawSync(data);
    const [method, body] = comp.length < data.length ? [8, comp] : [0, data];
    const crc = crc32(data);
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6); // UTF-8 names
    local.writeUInt16LE(method, 8);
    local.writeUInt16LE(0, 10);
    local.writeUInt16LE(0x21, 12); // 1980-01-01
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(body.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(name.length, 26);
    local.writeUInt16LE(0, 28);
    chunks.push(local, name, body);
    const cen = Buffer.alloc(46);
    cen.writeUInt32LE(0x02014b50, 0);
    cen.writeUInt16LE(20, 4);
    cen.writeUInt16LE(20, 6);
    cen.writeUInt16LE(0x0800, 8);
    cen.writeUInt16LE(method, 10);
    cen.writeUInt16LE(0, 12);
    cen.writeUInt16LE(0x21, 14);
    cen.writeUInt32LE(crc, 16);
    cen.writeUInt32LE(body.length, 20);
    cen.writeUInt32LE(data.length, 24);
    cen.writeUInt16LE(name.length, 28);
    cen.writeUInt32LE(offset, 42);
    central.push(cen, name);
    offset += 30 + name.length + body.length;
  }
  const cenBuf = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(files.length, 8);
  end.writeUInt16LE(files.length, 10);
  end.writeUInt32LE(cenBuf.length, 12);
  end.writeUInt32LE(offset, 16);
  fs.writeFileSync(outPath, Buffer.concat([...chunks, cenBuf, end]));
}

// What a mod script really has: modern JavaScript and the globals in recrafted.d.ts. No DOM, no Node ("types": []),
// and every file is a module, as the game loads them.
const SCRIPT_OPTIONS = {
  target: "ES2023",
  module: "ESNext",
  moduleDetection: "force",
  lib: ["ES2023"],
  types: [],
};

const fail = (message) => { throw new CliError(message); };
class CliError extends Error {}

const entryScript = (modID) => `game.on("playerJoin", ({ player }) => {
  game.chat.send("[${modID}] Welcome, " + player.name + "!");
});
`;

function cmdNew(rawName, targetDir, { split, empty, ts }) {
  if (!rawName || !/^[a-z0-9._-]+$/i.test(rawName)) fail("Usage: recrafted-mod new <mod-id> [dir] [--split | --empty | --ts]");
  if ([split, empty, ts].filter(Boolean).length > 1) fail("Use only one of --split, --empty and --ts.");
  // Manifest ids are reverse-DNS, lowercase, no hyphens ("my-mod" -> "com.example.my_mod").
  const modID = deriveModID(rawName);
  if (!modID) fail(`Cannot derive a valid mod id from '${rawName}'. Use e.g. com.example.my_mod.`);
  const dir = path.resolve(targetDir || rawName);
  if (fs.existsSync(path.join(dir, "mod.json"))) fail(`${dir} already holds a mod.`);
  const write = (rel, text) => {
    fs.mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true });
    fs.writeFileSync(path.join(dir, rel), text);
  };
  const json = (rel, value) => write(rel, JSON.stringify(value, null, 2) + "\n");

  json("mod.json", {
    modID,
    name: rawName,
    version: "0.1.0",
    apiVersion: SUPPORTED_API_VERSION,
    description: "Re:Crafted mod created with @recrafted/sdk.",
    ...(split ? {} : { main: "index.js" }),
    permissions: empty ? [] : ["events", "commands"],
    requires: ["recrafted.core"],
  });
  if (split) {
    write("Server/main.js", "// Runs where the world is simulated.\n" + entryScript(modID));
    write("Client/main.js", "// Runs on the player's computer: UI, keybinds, settings.\n");
  } else {
    write("index.js", empty ? "" : entryScript(modID));
  }

  fs.mkdirSync(path.join(dir, "types"), { recursive: true });
  const dtsSrc = path.join(sdkRoot, "recrafted.d.ts");
  if (fs.existsSync(dtsSrc)) fs.copyFileSync(dtsSrc, path.join(dir, "types", "recrafted.d.ts"));

  // JavaScript files use jsconfig.json in the project root, TypeScript files the tsconfig.json next to them: an editor
  // takes the nearest one, and with both in one folder it would ignore the jsconfig.
  json("jsconfig.json", {
    // TypeScript 6 is strict unless told otherwise, which plain JavaScript without type comments cannot satisfy.
    compilerOptions: { ...SCRIPT_OPTIONS, strict: false, noEmit: true },
    include: ["**/*.js", "types/**/*.d.ts"],
    exclude: ["node_modules", "src"],
  });
  if (ts) {
    write("src/index.ts", entryScript(modID));
    write("src/.autobuild", "recrafted-mod compiles this folder into the mod folder before it checks, packs or installs.\n");
    json("src/tsconfig.json", {
      compilerOptions: { ...SCRIPT_OPTIONS, strict: true, rootDir: ".", outDir: ".." },
      include: ["**/*.ts", "../types/**/*.d.ts"],
      exclude: ["node_modules"], // the default would exclude outDir, which holds these sources
    });
  }
  console.log(`Created Re:Crafted mod '${modID}' in ${dir}`);
  console.log(`Next: cd "${dir}" && recrafted-mod test`);
}

/// The mod.json of a .rcmod / .zip held in memory, or null.
function readZipEntry(buf, wanted) {
  let end = buf.length - 22;
  while (end >= 0 && buf.readUInt32LE(end) !== 0x06054b50) end--;
  if (end < 0) return null;
  let at = buf.readUInt32LE(end + 16);
  for (let i = buf.readUInt16LE(end + 10); i > 0 && buf.readUInt32LE(at) === 0x02014b50; i--) {
    const method = buf.readUInt16LE(at + 10), size = buf.readUInt32LE(at + 20), local = buf.readUInt32LE(at + 42);
    const nameLength = buf.readUInt16LE(at + 28);
    if (buf.toString("utf8", at + 46, at + 46 + nameLength) === wanted) {
      const from = local + 30 + buf.readUInt16LE(local + 26) + buf.readUInt16LE(local + 28);
      const body = buf.subarray(from, from + size);
      return method === 8 ? zlib.inflateRawSync(body) : body;
    }
    at += 46 + nameLength + buf.readUInt16LE(at + 30) + buf.readUInt16LE(at + 32);
  }
  return null;
}

/// The manifest of a mod folder or archive, or null when it has no readable one.
function readManifest(target) {
  try {
    const text = fs.statSync(target).isDirectory()
      ? fs.readFileSync(path.join(target, "mod.json"), "utf8")
      : readZipEntry(fs.readFileSync(target), "mod.json")?.toString("utf8");
    const manifest = text === undefined ? null : JSON.parse(text);
    return manifest && typeof manifest.modID === "string" ? manifest : null;
  } catch {
    return null;
  }
}

/// Compiles `src/` of a project made with `new --ts`.
function buildTypeScript(dir) {
  if (!fs.existsSync(path.join(dir, "src", ".autobuild"))) return;
  const local = path.join(dir, "node_modules", "typescript", "bin", "tsc");
  const result = fs.existsSync(local)
    ? spawnSync(process.execPath, [local, "-p", path.join(dir, "src")], { stdio: "inherit" })
    : spawnSync("tsc", ["-p", "src"], { cwd: dir, stdio: "inherit", shell: process.platform === "win32" });
  if (result.error) fail("TypeScript is not installed: npm install -g typescript");
  if (result.status !== 0) fail("TypeScript compilation failed.");
}

/// Validates a mod folder: mod.json and the syntax of every script. Returns the manifest.
function checkMod(dir) {
  const manifestPath = path.join(dir, "mod.json");
  if (!fs.existsSync(manifestPath)) fail(`${manifestPath} not found.`);
  buildTypeScript(dir);
  let manifest;
  try {
    manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
  } catch (e) {
    fail(`${manifestPath} is not valid JSON: ${e.message}`);
  }
  const problems = validateManifest(manifest, dir);
  for (const rel of listPackFiles(dir)) {
    if (!/\.m?js$/i.test(rel) || rel.startsWith("src/")) continue;
    const result = spawnSync(process.execPath, ["--input-type=module", "--check"], { input: fs.readFileSync(path.join(dir, rel)), encoding: "utf8" });
    if (result.status !== 0) {
      const line = /\[stdin\]:(\d+)/.exec(result.stderr)?.[1];
      problems.push(`${rel}${line ? `:${line}` : ""}: ${/^SyntaxError.*$/m.exec(result.stderr)?.[0] ?? "syntax error"}`);
    }
  }
  if (problems.length > 0) fail(`invalid mod in ${dir}:\n${problems.map((p) => `  - ${p}`).join("\n")}`);
  return manifest;
}

function cmdPack(dirArg, outArg) {
  const dir = path.resolve(dirArg || ".");
  const manifest = checkMod(dir);
  const outPath = path.resolve(outArg || `${manifest.modID}-${manifest.version}.rcmod`);
  const files = listPackFiles(dir, outPath);
  writeZip(dir, files, outPath);
  console.log(`Packaged ${outPath} (${files.length} files)`);
}

/// Every installed copy of `modID`, as paths in the mods folder.
function installedCopies(modID) {
  const modsDir = defaultModsDir();
  if (!fs.existsSync(modsDir)) return [];
  return fs.readdirSync(modsDir)
    .filter((name) => !name.startsWith("."))
    .map((name) => path.join(modsDir, name))
    .filter((item) => readManifest(item)?.modID === modID);
}

function cmdInstall(targetArg) {
  const src = path.resolve(targetArg || ".");
  if (!fs.existsSync(src)) fail(`${src} not found.`);
  const isDir = fs.statSync(src).isDirectory();
  const manifest = isDir ? checkMod(src) : readManifest(src);
  if (!manifest || !isValidModID(manifest.modID)) fail(`${src} has no mod.json with a valid modID.`);
  const modsDir = defaultModsDir();
  const inside = path.relative(modsDir, src);
  if (inside && !inside.startsWith("..") && !path.isAbsolute(inside)) fail(`${src} is already in the mods folder.`);
  fs.mkdirSync(modsDir, { recursive: true });

  // The game loads one copy of an id, so older ones (another version, an unpacked folder) go.
  const dst = path.join(modsDir, `${manifest.modID}.rcmod`);
  const old = installedCopies(manifest.modID).filter((item) => item !== dst);
  const staged = path.join(modsDir, `.${manifest.modID}.tmp`);
  if (isDir) writeZip(src, listPackFiles(src), staged);
  else fs.copyFileSync(src, staged);
  fs.renameSync(staged, dst);
  for (const item of old) {
    fs.rmSync(item, { recursive: true, force: true });
    console.log(`Removed the older copy ${item}`);
  }
  console.log(`Installed ${manifest.modID} ${manifest.version ?? ""} -> ${dst}`);
}

function cmdUninstall(modID) {
  if (!modID) fail("Usage: recrafted-mod uninstall <mod-id>");
  const copies = installedCopies(modID);
  if (copies.length === 0) fail(`${modID} is not installed.`);
  for (const item of copies) {
    fs.rmSync(item, { recursive: true, force: true });
    console.log(`Removed ${item}`);
  }
}

function cmdList() {
  const modsDir = defaultModsDir();
  const names = fs.existsSync(modsDir) ? fs.readdirSync(modsDir).filter((n) => !n.startsWith(".")).sort() : [];
  let count = 0;
  for (const name of names) {
    const m = readManifest(path.join(modsDir, name));
    if (!m) continue;
    console.log(`${m.modID}  ${m.version ?? "?"}  ${name}`);
    count++;
  }
  if (count === 0) console.log(`No mods in ${modsDir}`);
}

// Printed by the game's `--modtest` (Sources/RCModAPI/ModTestRunner.swift).
const TEST_MARKER = "recrafted-modtest-1";

/// The game's executable: `--exe`, RECRAFTED_GAME, the path the game wrote when it last started, or the usual place.
function findGame(exe) {
  let recorded;
  try { recorded = fs.readFileSync(path.join(path.dirname(defaultModsDir()), "game-path.txt"), "utf8").trim(); } catch {}
  const usual = process.platform === "darwin" ? "/Applications/ReCrafted.app/Contents/MacOS/ReCrafted" : undefined;
  const asked = exe || process.env.RECRAFTED_GAME;
  if (asked) return fs.existsSync(asked) ? path.resolve(asked) : fail(`No game at ${asked}`);
  return [recorded, usual].find((p) => p && fs.existsSync(p));
}

const NO_GAME = "Re:Crafted was not found. Start the game once, or pass --exe <path> (or set RECRAFTED_GAME).";

/// Runs the mod in the game's script engine, without a window. Returns true when it passes.
function cmdTest(targetArg, flags) {
  const target = path.resolve(targetArg || ".");
  if (!fs.existsSync(target)) fail(`${target} not found.`);
  if (fs.statSync(target).isDirectory()) checkMod(target);
  const exe = findGame(flags.exe) ?? fail(NO_GAME);
  // An older build does not know --modtest and would open the game instead.
  if (!fs.readFileSync(exe).includes(TEST_MARKER)) fail(`${exe} is too old for 'test'. Update the game.`);
  const args = ["--modtest", target];
  for (const key of ["ticks", "game"]) if (flags[key] !== undefined) args.push(`--${key}`, flags[key]);
  for (const key of ["command", "key", "with"]) {
    for (const value of flags[key] ?? []) args.push(`--${key}`, key === "with" ? path.resolve(value) : value);
  }
  const result = spawnSync(exe, args, { stdio: ["ignore", "pipe", "pipe"], encoding: "utf8", timeout: 120_000, maxBuffer: 64 * 1024 * 1024 });
  process.stdout.write(result.stdout ?? "");
  process.stderr.write(result.stderr ?? "");
  if (result.error) fail(`Could not run the test: ${result.error.message}`);
  return result.status === 0;
}

function cmdRun(targetArg, flags) {
  const exe = findGame(flags.exe) ?? fail(NO_GAME);
  cmdInstall(targetArg);
  const child = spawn(exe, [], { detached: true, stdio: "ignore" });
  child.on("error", (e) => { console.error(`Error: could not start ${exe}: ${e.message}`); process.exitCode = 1; });
  child.unref();
  console.log(`Started ${exe}`);
}

/// Installs, and tests when the game is there, after every change in a mod folder.
function cmdWatch(dirArg, flags) {
  const dir = path.resolve(dirArg || ".");
  if (!fs.existsSync(path.join(dir, "mod.json"))) fail(`${dir} has no mod.json.`);
  const built = fs.existsSync(path.join(dir, "src", ".autobuild"));
  const cycle = () => {
    console.log(`\n--- ${new Date().toLocaleTimeString()}`);
    try {
      cmdInstall(dir);
      if (findGame(flags.exe)) cmdTest(dir, flags);
      console.log("Leave and reopen the world to load the change.");
    } catch (e) {
      console.error(`Error: ${e.message}`);
    }
  };
  cycle();
  let timer;
  fs.watch(dir, { recursive: true }, (event, name) => {
    const rel = String(name ?? "").replace(/\\/g, "/");
    if (/(^|\/)(\.git|node_modules)(\/|$)|\.rcmod$|~$|\.sw.$/.test(rel)) return;
    if (built && /\.m?js$/.test(rel)) return; // compiler output
    clearTimeout(timer);
    timer = setTimeout(cycle, 300);
  });
}

const HELP = `Re:Crafted Mod SDK CLI (@recrafted/sdk)

  recrafted-mod new <mod-id> [dir]     Create a project (--split: Server/ and Client/, --empty: no code, --ts: TypeScript)
  recrafted-mod check [dir]            Validate mod.json and script syntax
  recrafted-mod test [dir-or-rcmod]    Run the mod in the game's script engine, without opening a window
      --command "name args"   run a chat command      --key <id>     press a keybind
      --ticks <n>             ticks to run (100)      --game <id>    custom game to start
      --with <dir-or-rcmod>   also load a dependency
  recrafted-mod pack [dir] [-o file]   Package into a .rcmod archive
  recrafted-mod install [dir-or-rcmod] Install, replacing older copies of the same mod
  recrafted-mod run [dir-or-rcmod]     Install, then start the game
  recrafted-mod watch [dir]            Install and test again after every change
  recrafted-mod list                   Installed mods
  recrafted-mod uninstall <mod-id>     Remove an installed mod
  recrafted-mod mods-dir               The game's mods folder

[dir] defaults to the current folder. test, run and watch take --exe <path> for a game in an unusual place.`;

const SWITCHES = ["split", "empty", "ts"];
const VALUES = ["o", "exe", "ticks", "game"];
const LISTS = ["command", "key", "with"];

function parseArgs(argv) {
  const words = [], flags = {};
  for (let i = 0; i < argv.length; i++) {
    if (!argv[i].startsWith("-")) { words.push(argv[i]); continue; }
    const name = argv[i].replace(/^--?/, "");
    if (SWITCHES.includes(name)) flags[name] = true;
    else if (VALUES.includes(name) || LISTS.includes(name)) {
      if (i + 1 >= argv.length) fail(`${argv[i]} needs a value.`);
      if (LISTS.includes(name)) (flags[name] ??= []).push(argv[++i]);
      else flags[name] = argv[++i];
    } else fail(`Unknown option ${argv[i]}`);
  }
  return { words, flags };
}

try {
  const { words: [cmd, ...rest], flags } = parseArgs(process.argv.slice(2));
  switch (cmd) {
    case "new":
    case "init": cmdNew(rest[0], rest[1], flags); break;
    case "check": {
      const m = checkMod(path.resolve(rest[0] || "."));
      console.log(`${m.modID} ${m.version} is valid.`);
      break;
    }
    case "test": if (!cmdTest(rest[0], flags)) process.exitCode = 1; break;
    case "pack": cmdPack(rest[0], flags.o); break;
    case "install": cmdInstall(rest[0]); break;
    case "uninstall": cmdUninstall(rest[0]); break;
    case "list": cmdList(); break;
    case "run": cmdRun(rest[0], flags); break;
    case "watch": cmdWatch(rest[0], flags); break;
    case "mods-dir": console.log(defaultModsDir()); break;
    case undefined:
    case "help": console.log(HELP); break;
    default: fail(`Unknown command '${cmd}'.\n\n${HELP}`);
  }
} catch (e) {
  if (!(e instanceof CliError)) throw e;
  console.error(`Error: ${e.message}`);
  process.exitCode = 1;
}
