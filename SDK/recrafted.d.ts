// Re:Crafted Mod SDK TypeScript Definitions
//
// Permissions: calls marked "Requires permission" throw a JS error unless the mod lists that
// permission in mod.json. There is no approval prompt: everything a mod lists is granted, except
// that scripts running on a client joined to a server never get world.write or player.write.
// Unmarked calls need no permission.
//
// Setup: keep this file in the project and use the jsconfig.json / tsconfig.json that
// `rcmod-sdk init` writes ("lib": ["ES2023"], "types": []), so the editor offers exactly
// what the game has: no DOM, no Node, no setTimeout (use game.scheduler).
//
// Time limits: a script gets 50 ms per entry (event, command, hook, packet, module top level)
// outside the per-tick budget. A mod that times out 3 times in a row is disabled and the
// error is logged.
//
// mod.json: { "modID": "com.example.my_mod", "name", "version", "main": "index.js",
//             "apiVersion": 1 (optional, default 1; newer than the game supports is rejected),
//             "permissions": [...], "requires": [...], "loadAfter": [...], "packs": [...],
//             "games": [...], "gameModes": [...], "worldTypes": [...], "onlyInGames": false }   (see ModGameManifest)
// Each mod has a 64 MiB QuickJS memory limit. Export function onUnload() from the entry
// module to run cleanup before storage is flushed on normal unload, reload or world exit.

/**
 * A position or vector. NaN, infinity and missing components are refused with an error by every call that takes one.
 * A block position outside +-30,000,000 also throws. What happens outside the world border or the build height depends on the
 * call: teleports and spawns are clamped to the nearest allowed position, block writes and explosions are refused (false).
 */
export interface Vec3 {
  x: number;
  y: number;
  z: number;
}

export type BlockId = string; // e.g. "minecraft:stone"
export type Unsubscribe = () => void;
export type GameMode = "survival" | "creative" | "adventure" | "spectator";
export type Permission =
  | "world.write"
  | "player.write"
  | "structures"
  | "render"
  | "registries"
  | "commands"
  | "network"
  | "worldgen"
  | "events";

export interface PlayerInventory {
  /** 0–8 hotbar, 9–35 main, 36–39 feet through head, 40 offhand. */
  readonly size: 41;
  get(slot: number): { id: string; count: number } | null;
  items(): ({ id: string; count: number } | null)[];
  /** Requires player.write. Replaces the slot with a plain stack or clears it. */
  set(slot: number, item: { id: string; count?: number } | null): boolean;
  /** Requires player.write. */
  clear(slot: number): boolean;
}

/** Snapshot fields are refreshed by reading game.players again. Queries visit live state. */
export interface Player {
  readonly id: string;
  readonly name: string;
  readonly position: Vec3;
  readonly health: number;
  readonly maxHealth: number;
  readonly hunger: number;
  readonly saturation: number;
  readonly inventory: PlayerInventory;
  readonly gameMode: GameMode;
  /** False for a vanilla client on your LAN world: it cannot show ui views, so tell it through chat or titles. */
  readonly canShowUI: boolean;
  /** Requires player.write. Clamped to maxHealth. Zero triggers death. */
  setHealth(amount: number): boolean;
  /** Requires player.write. */
  heal(amount: number): boolean;
  /** Requires player.write. Returns false if the host rejects the hit. */
  hurt(amount: number): boolean;
  /** Requires player.write. Food is an integer 0–20. Saturation is 0–food. */
  setHunger(food: number, saturation?: number): boolean;
  /** Base value, without temporary effect modifiers. */
  getAttribute(id: string): number | undefined;
  /** Requires player.write. Unknown attributes and out-of-range values return false. */
  setAttribute(id: string, value: number): boolean;
  /** Requires player.write. Restores the default base value. */
  resetAttribute(id: string): boolean;
  give(item: string, count?: number): void;
  /**
   * The position is clamped to the world border, +-30,000,000 and the build height (like vanilla's WorldBorder.clampToBounds).
   * Changing dimension is not supported: a `dimension` other than the one the host is in does nothing.
   */
  teleport(to: Vec3, dimension?: string): void;
  /**
   * Where the player comes back after dying, in the dimension the host is in. Clamped like a teleport. The host's is saved
   * with the world; a guest's lasts until they leave, so set it again on `playerJoin`.
   */
  setSpawnPoint(to: Vec3): void;
  sendMessage(text: string): void;
  addEffect(effectId: string, durationTicks: number, amplifier?: number): void;
  clearEffects(): void;
  setGameMode(mode: GameMode): void;
}

export interface GameEvents {
  tick: { tick: number };
  playerJoin: { player: Player };
  /** The world's custom game started, after its entry function ran. `isNew` is true the first time in a world. */
  gameStart: { isNew: boolean };
  playerLeave: { player: Player };
  playerDeath: { player: Player; killer?: Player };
  advancementGranted: { player: Player; advancementID: string };
  blockBroken: { player: Player; pos: Vec3; block: BlockId };
  blocksChanged: { sections: Vec3[] };
  chunksLoaded: { chunks: { x: number; z: number }[] };
  chunksUnloaded: { chunks: { x: number; z: number }[] };
}

/** Thrown when a script calls an API that does not belong to its side (see "Client and server scripts" in the SDK README). */
export interface SideError extends Error { readonly name: "SideError" }

// ---- Settings (client side) -------------------------------------------------------------------------------------------
// `game.settings` is for scripts that run on the client: `Client/` scripts, `main.client`, and flat scripts on a host that runs
// a client. In `Server/` scripts the namespace throws a SideError. Values are validated, saved per mod outside the world
// (`mod_settings/<modID>.json`) and shown under Options > Mod Settings, one tab per registered tab, grouped by mod.

type SettingsCommon = {
  /** Unique within the mod across all of its tabs. 1-64 letters, digits, `_`, `-` or `.`. */
  id: string;
  label: string;
  /** Shown as a tooltip. */
  description?: string;
};

/** A stored value is validated against its definition: type, range (clamped and snapped to `step`) and options. */
export type SettingDefinition =
  | (SettingsCommon & { type: "toggle"; default?: boolean; onChange?: (value: boolean, previous: boolean | null) => void })
  | (SettingsCommon & { type: "slider"; min: number; max: number; step?: number; default?: number; onChange?: (value: number, previous: number | null) => void })
  | (SettingsCommon & { type: "number"; min?: number; max?: number; step?: number; default?: number; onChange?: (value: number, previous: number | null) => void })
  | (SettingsCommon & { type: "choice"; options: (string | { value: string; label?: string })[]; default?: string; onChange?: (value: string, previous: string | null) => void })
  | (SettingsCommon & { type: "text"; maxLength?: number; default?: string; onChange?: (value: string, previous: string | null) => void })
  /** Stores a key name such as "G" (the same names `keyInput` reports); "" is unbound. */
  | (SettingsCommon & { type: "keybind"; default?: string; onChange?: (value: string, previous: string | null) => void })
  /** A heading inside the tab. `id` is optional. */
  | { type: "header"; label: string; id?: string }
  /** Runs `onClick` when pressed in the options screen. */
  | (SettingsCommon & { type: "button"; onClick: () => void });

/** What `add` returns for a `header` or a `button`: a row without a value. */
export interface SettingRow {
  readonly id: string;
  readonly type: string;
}

export interface SettingHandle<T = unknown> extends SettingRow {
  /** The current value. */
  get(): T;
  /** Validates and stores a value, runs `onChange`. False when the value does not fit the definition. */
  set(value: T): boolean;
}

export interface SettingsTab {
  readonly id: string;
  readonly title: string;
  /** Adds a row. Throws on an invalid definition, a duplicate id on another tab, or a default outside min/max. */
  add(def: Extract<SettingDefinition, { type: "header" | "button" }>): SettingRow;
  add(def: Exclude<SettingDefinition, { type: "header" | "button" }>): SettingHandle<any>;
}

export interface SettingsAPI {
  /** Registers (or updates) a tab. Registering the same id again returns the same tab. A mod may have up to 16 tabs and 256 settings. */
  registerTab(def: { id: string; title: string; icon?: string }): SettingsTab;
  /** A setting of this mod, or `get(modId, key)` of another mod (its stored value, or the default while that mod's tabs are known). */
  get(key: string): any;
  get(modId: string, key: string): any;
  /** Same as `handle.set`. */
  set(key: string, value: unknown): boolean;
  /** Back to the default. */
  reset(key: string): void;
}

export interface Game {
  /** Where this script runs: `"server"` for scripts that simulate the world (singleplayer, LAN host) and `"client"` for
   *  scripts that draw and take input. Flat packages see the side their host plays: `"server"` in singleplayer and on a LAN
   *  host, `"client"` on a client joined to another server. */
  readonly side: "client" | "server";
  /** Whether this script covers the client layer (a flat script in singleplayer is both client and server). */
  readonly isClient: boolean;
  /** Whether this script covers the simulation layer. */
  readonly isServer: boolean;
  /** Client-side settings tabs. Needs no permission. */
  readonly settings: SettingsAPI;
  /** Rebindable client keyboard actions. Needs no permission. */
  readonly keybinds: KeybindsAPI;
  /** Bare IDs are scoped to this mod. Scores use signed 32-bit integers. */
  readonly scoreboard: {
    create(id: string, label?: string): boolean;
    remove(id: string): boolean;
    show(id: string | null): boolean;
    get(id: string, holder: Player | string): number | null;
    set(id: string, holder: Player | string, value: number): number;
    add(id: string, holder: Player | string, delta: number): number;
    reset(id: string, holder: Player | string): null;
  };
  readonly bossbar: {
    set(id: string, options: {
      name?: string; value?: number; max?: number; visible?: boolean;
      color?: "pink" | "blue" | "red" | "green" | "yellow" | "purple" | "white";
      style?: "progress" | "notched_6" | "notched_10" | "notched_12" | "notched_20";
    }): boolean;
    remove(id: string): boolean;
  };
  /** Times are measured in ticks. Omit the player to reach everyone. */
  readonly title: {
    show(options: string | { title: string; subtitle?: string; fadeIn?: number; stay?: number; fadeOut?: number }, player?: Player | string): boolean;
    actionBar(text: string, player?: Player | string): boolean;
    clear(player?: Player | string): boolean;
  };
  readonly players: readonly Player[];
  /** The custom game this world runs, from any mod; null in regular Minecraft. */
  readonly current: CurrentGame | null;
  /** The game mode and world type picked on Create World. null when joined to a server that does not say. */
  readonly gameMode: WorldChoice | null;
  readonly worldType: WorldTypeChoice | null;
  readonly tick: number;
  splash: {
    show(opts: { title: string; subtitle?: string; ticks?: number }): void;
  };
  chat: {
    send(text: string, to?: Player): void;
  };
  scheduler: {
    after(ticks: number, fn: () => void): Unsubscribe;
    every(ticks: number, fn: () => void): Unsubscribe;
  };
  on<K extends keyof GameEvents>(event: K, fn: (e: GameEvents[K]) => void): Unsubscribe;
}

/** Only `playerSettings` health, hunger, gameMode and the first spawn point are applied so far; the rest is read and ignored. */
export interface SlateDefinition {
  gameRules?: Record<string, boolean | number>;
  startingGear?: {
    items: { id: string; count: number }[];
    armor?: string[];
    offhand?: string;
  };
  playerSettings?: {
    health?: number;
    hunger?: number;
    spawns?: Vec3[];
    gameMode?: GameMode;
  };
  worldSettings?: {
    preset?: string;
    seed?: number;
    dimensions?: string[];
  };
  worldData?: {
    schematic?: string;
    template?: string;
  };
}

export interface MatchEvents extends GameEvents {
  matchStart: Record<string, never>;
  matchEnd: { winner?: Player };
  roundStart: { round: number };
}

/**
 * The argument of a `minigames[].entryFunction`. Nothing in the game starts a minigame yet, so use a custom game
 * (`games` in mod.json) instead. `roundStart` is never sent.
 */
export interface Match {
  readonly players: readonly Player[];
  on<K extends keyof MatchEvents>(event: K, fn: (e: MatchEvents[K]) => void): Unsubscribe;
  loadSlate(name: string): void;
  createSlate(def: SlateDefinition): string;
  resetToSnapshot(): void;
  declareWinner(player: Player): void;
  end(): void;
}

export type MinigameEntry = (match: Match) => void;

// ---- UI -----------------------------------------------------------------------------------------------------------------
// Build a view from elements, keep changing values in `ui.state`, and show it as a HUD or a screen. A view given as a function
// is drawn again whenever a state it read changes. Needs no permission.
//
// Client scripts draw for their own player. Server scripts pass `to` and reach every Re:Crafted player; vanilla clients see
// nothing, so also tell them through chat, titles, the scoreboard or boss bars.

export interface UIState<T> {
  value: T;
  /** Changes the value in place, or to what the function returns, and redraws. */
  update(fn: (value: T) => T | void): this;
}

/** A plain value, a state, or a function that is called while drawing. */
export type UIValue<T> = T | UIState<T> | ((viewer: Player) => T);
export type UIChild = UIElement | UIState<any> | string | number | boolean | null | undefined | UIChild[] | ((viewer: Player) => UIChild);
/** `#rgb`, `#rrggbb`, `#aarrggbb`, a chat colour such as "gold", "transparent", or a role of the current style. */
export type UIColor = "text" | "muted" | "accent" | (string & {});
export type UIAlign = "stretch" | "start" | "center" | "end";
export type UIAnchor = "top-left" | "top" | "top-right" | "left" | "center" | "right" | "bottom-left" | "bottom" | "bottom-right";
/** GitHub-style alert/prompt callout variants. */
export type UICalloutKind = "note" | "tip" | "important" | "warning" | "caution";

/** Every modifier returns the element, so calls can be chained. Sizes are GUI pixels. */
export interface UIElement {
  readonly kind: string;
  padding(px: UIValue<number>): this;
  width(px: UIValue<number>): this;
  height(px: UIValue<number>): this;
  /** Share of the free space this element takes in its row or column. */
  grow(share?: UIValue<number>): this;
  spacing(px: UIValue<number>): this;
  /** Scale of text and items. */
  size(scale: UIValue<number>): this;
  align(a: UIValue<UIAlign>): this;
  color(c: UIValue<UIColor>): this;
  background(c: UIValue<UIColor>): this;
  border(c: UIValue<UIColor>): this;
  tooltip(text: UIValue<string>): this;
  /** Custom heading for a callout prompt. */
  title(text: UIValue<string>): this;
  disabled(off?: UIValue<boolean>): this;
  /** The main button of a screen. */
  primary(on?: UIValue<boolean>): this;
  /** Keeps focus and scroll position when elements before it come and go. */
  id(id: string): this;
}

export interface UITextField extends UIElement {
  /** Enter was pressed. */
  onSubmit(fn: (text: string, player: Player) => void): this;
}

export interface UIContainerOptions {
  id?: string;
  padding?: UIValue<number>; width?: UIValue<number>; height?: UIValue<number>; grow?: UIValue<number>; spacing?: UIValue<number>;
  align?: UIValue<UIAlign>; background?: UIValue<UIColor>; border?: UIValue<UIColor>; tooltip?: UIValue<string>; title?: UIValue<string>; disabled?: UIValue<boolean>;
}
type UIContainer = {
  (options: UIContainerOptions, ...children: UIChild[]): UIElement;
  (...children: UIChild[]): UIElement;
};

export interface UIMountOptions {
  /** "vanilla" looks like Minecraft's own screens, "recrafted" like Re:Crafted's. Defaults to `ui.defaultStyle`. */
  style?: "vanilla" | "recrafted";
  /** Who sees it. Required in server scripts, not available in client ones. "all" includes players who join later. */
  to?: Player | string | (Player | string)[] | "all";
}
export interface UIHudOptions extends UIMountOptions { anchor?: UIAnchor }
export interface UIScreenOptions extends UIMountOptions {
  title?: UIValue<string>;
  /** false: Esc opens the pause menu and the screen stays until the script closes it. */
  closable?: boolean;
  /** The player closed it. */
  onClose?: (player: Player) => void;
}

/** Call it to take the view away. */
export interface UIHandle {
  (): void;
  close(): void;
  hide(): void;
  /** Draws again after a change that is not in a state. */
  update(): void;
  readonly isOpen: boolean;
}
/** A function that names its `player` parameter is drawn once per viewer. */
export type UIView = UIChild | (() => UIChild) | ((player: Player) => UIChild);

/** Handlers get the player who used the control. A control bound to a state changes that state first. */
export interface UIKit {
  defaultStyle: "vanilla" | "recrafted";
  state<T>(value: T): UIState<T>;
  hud: { show(view: UIView, options?: UIHudOptions): UIHandle };
  screen: {
    /** Replaces the screen of this mod that is open. */
    open(view: UIView, options?: UIScreenOptions): UIHandle;
    close(player?: Player | string | (Player | string)[]): void;
  };
  text(value: UIValue<string | number>): UIElement;
  button(label: UIValue<string>, onClick?: (player: Player) => void): UIElement;
  toggle(label: UIValue<string>, value: UIValue<boolean>, onChange?: (on: boolean, player: Player) => void): UIElement;
  slider(label: UIValue<string>, value: UIValue<number>, range?: { min?: number; max?: number; step?: number }, onChange?: (value: number, player: Player) => void): UIElement;
  textField(value: UIValue<string>, options?: { placeholder?: string; maxLength?: number }, onChange?: (text: string, player: Player) => void): UITextField;
  picker(label: UIValue<string>, value: UIValue<string>, options: UIValue<(string | { id: string; label?: string })[] | Record<string, string>>, onChange?: (id: string, player: Player) => void): UIElement;
  progress(value: UIValue<number>, max?: UIValue<number>): UIElement;
  item(id: UIValue<string>, count?: UIValue<number>): UIElement;
  column: UIContainer;
  row: UIContainer;
  scroll: UIContainer;
  grid(columns: number, ...children: UIChild[]): UIElement;
  /** A titled group. */
  section(title: UIValue<string>, ...children: UIChild[]): UIElement;
  /** A GitHub-style alert/prompt callout with a left accent bar, icon, heading, optional body text and child elements. */
  callout(variant: UICalloutKind, text?: UIValue<string>, ...children: UIChild[]): UIElement;
  /** Blue informational callout prompt. */
  note(text?: UIValue<string>, ...children: UIChild[]): UIElement;
  /** Green helpful advice callout prompt. */
  tip(text?: UIValue<string>, ...children: UIChild[]): UIElement;
  /** Purple key information callout prompt. */
  important(text?: UIValue<string>, ...children: UIChild[]): UIElement;
  /** Amber warning callout prompt. */
  warning(text?: UIValue<string>, ...children: UIChild[]): UIElement;
  /** Red caution callout prompt. */
  caution(text?: UIValue<string>, ...children: UIChild[]): UIElement;
  divider(): UIElement;
  spacer(px?: UIValue<number>): UIElement;
  /** Freeform 2D HUD canvas overlay (retained layers drawn in UIContext coordinates). */
  canvas: UICanvasAPI;
  /** Custom HUD status bars (mana, stamina, shield, boss-style, segmented, notched). */
  statusBar: UIStatusBarAPI;
}

export interface UICanvasTextOptions {
  scale?: number;
  shadow?: boolean;
  align?: "left" | "center" | "right";
}

export interface UICanvasAPI {
  getWidth(): number;
  getHeight(): number;
  getScale(): number;
  begin(layer?: string): void;
  end(): void;
  clear(layer?: string): void;
  remove(layer?: string): void;
  rect(x: number, y: number, w: number, h: number, color: UIColor): void;
  roundedRect(x: number, y: number, w: number, h: number, radius: number, color: UIColor): void;
  strokeRect(x: number, y: number, w: number, h: number, color: UIColor, thickness?: number): void;
  circle(cx: number, cy: number, r: number, color: UIColor): void;
  strokeCircle(cx: number, cy: number, r: number, color: UIColor, thickness?: number): void;
  line(x1: number, y1: number, x2: number, y2: number, color: UIColor, thickness?: number): void;
  text(text: string, x: number, y: number, color?: UIColor, options?: UICanvasTextOptions): void;
}

export type UIStatusBarStyle = "solid" | "segmented" | "notched";
export type UIStatusBarAnchor =
  | "top-left"
  | "top"
  | "top-right"
  | "bottom-left"
  | "bottom"
  | "bottom-right"
  | "above-hotbar";

export interface UIStatusBarOptions {
  label?: string;
  value?: number;
  max?: number;
  color?: UIColor;
  background?: UIColor;
  border?: UIColor;
  anchor?: UIStatusBarAnchor;
  style?: UIStatusBarStyle;
  segments?: number;
  width?: number;
  height?: number;
  showValue?: boolean;
  visible?: boolean;
  priority?: number;
}

export interface UIStatusBarHandle {
  readonly id: string;
  setValue(value: number, max?: number): void;
  setLabel(label: string): void;
  setColor(color: UIColor): void;
  setVisible(visible: boolean): void;
  update(options: UIStatusBarOptions): void;
  remove(): void;
}

export interface UIStatusBarAPI {
  create(id: string, options?: UIStatusBarOptions): UIStatusBarHandle;
  update(id: string, options: UIStatusBarOptions): void;
  remove(id: string): void;
  list(): string[];
  clear(): void;
}

// ---- Custom games ---------------------------------------------------------------------------------------------------------

export interface WorldChoice {
  readonly id: string;
  /** The mod that declares it; null for the built-in ones. */
  readonly modID: string | null;
  readonly name: string;
  /** The built-in game mode or world type behind it. */
  readonly base: string;
}
export interface WorldTypeChoice extends WorldChoice {
  /** The type's `customize.options`, as set by the player. */
  readonly options: Readonly<Record<string, boolean | number | string>>;
}

export interface CurrentGame {
  readonly modID: string;
  readonly id: string;
  readonly name: string;
  /** What the player chose under Options on Create World, by option id. */
  readonly options: Readonly<Record<string, any>>;
}

/** What the `entryFunction` of a game gets. It runs on the server side, each time the world opens. */
export interface GameSession extends CurrentGame {
  readonly gameMode: WorldChoice | null;
  readonly worldType: WorldTypeChoice | null;
  /** true the first time in this world. */
  readonly isNew: boolean;
  readonly players: readonly Player[];
  on<K extends keyof GameEvents>(event: K, fn: (e: GameEvents[K]) => void): Unsubscribe;
  /** `ui.hud.show` and `ui.screen.open` for everyone. */
  hud(view: UIView, options?: UIHudOptions): UIHandle;
  screen(view: UIView, options?: UIScreenOptions): UIHandle;
  broadcast(text: string): void;
}
export type GameEntry = (session: GameSession) => void | Promise<void>;

/** A block id with optional properties: `oak_stairs[facing=east]`. */
export type BlockState = string;

/** A picture for a game (constructions up to 8x8x8 blocks), game mode or world type (up to 2x2x2).
 *  - `"diamond_sword"`: an item or block as it looks in the inventory
 *  - `"icons/a.png"` or `{ image }`: a picture; square frames below one another animate, `frameTime` in ticks (or from `a.png.mcmeta`)
 *  - `"icons/a.nbt"` or `{ structure }`: a build saved with a structure block
 *  - `{ layers, key }`: layers bottom to top, rows north to south, one character per block west to east, `.` or space for air
 *  - `{ build }`: steps such as `"0 0 0 stone"`, `"0 0 0 7 0 7 grass_block"` (a filled box) and `"3 1 3 air"`
 *  Constructions are seen from the angle of inventory blocks with the north-east corner in front; `turn` rotates that by quarter turns. */
export type ModIcon =
  | string
  | { image: string; frameTime?: number }
  | { structure: string; turn?: 0 | 1 | 2 | 3 }
  | { layers: string[][]; key: Record<string, BlockState>; turn?: 0 | 1 | 2 | 3 }
  | { build: string[]; turn?: 0 | 1 | 2 | 3 };

export type BuiltInGameMode = "survival" | "hardcore" | "creative" | "adventure" | "spectator";
export type BuiltInWorldType = "default" | "superflat" | "large_biomes" | "amplified" | "single_biome" | "flat_all_dimensions" | "caves" | "floating_islands" | "debug";
type GameRules = Record<string, boolean | number>;

/** An entry of the Game Mode menu. It starts as a copy of `base` and changes what it names. */
export interface ModGameMode {
  base: BuiltInGameMode | (string & {});
  id?: string; name?: string; description?: string; icon?: ModIcon;
  difficulty?: "peaceful" | "easy" | "normal" | "hard";
  allowCommands?: boolean;
  gameRules?: GameRules;
}

/** An entry of the World Type menu. */
export interface ModWorldType {
  base: BuiltInWorldType | (string & {});
  id?: string; name?: string; description?: string; icon?: ModIcon;
  /** Superflat only, bottom to top: `["bedrock", "2*dirt", "grass_block"]`. */
  layers?: string[];
  biome?: string;
  seed?: number | string;
  structures?: boolean;
  borderSize?: number;
  gameRules?: GameRules;
  /** The Customize button in the World Type menu. `true` offers all `base` can change, `false` hides the button.
   *  Left out, it works like `base`, except that a type with its own `layers` or `biome` keeps them fixed. */
  customize?: boolean | ModWorldCustomize;
  /** Your own terrain in place of `base`'s (use `base: "default"`). Needs the "worldgen" permission. */
  generator?: ModTerrainGenerator;
  /** "void" empties the Nether. */
  nether?: "void" | "normal";
}

/** The terrain of a world type. */
export interface ModTerrainGenerator {
  shape?: "hills" | "flat" | "islands";
  /** Average surface height (70). */
  height?: number;
  /** How far hills reach above and below it (24). */
  variation?: number;
  /** Width of a hill or island in blocks (128). */
  scale?: number;
  /** Ignored for islands (62). */
  seaLevel?: number;
  stone?: string;
  fluid?: string;
  bedrock?: boolean;
  caves?: boolean;
  /** Your biome ids or vanilla ones. */
  biomes?: string[];
  biomeSize?: number;
  /** Structure ids to place; left out, every mod structure whose biomes fit. */
  structures?: string[];
  /** Place mod ores (true). */
  ores?: boolean;
}

/** A biome a mod adds. */
export interface ModBiome {
  /** `"<last part of modID>:name"`. */
  id: string;
  /** Vanilla biome it takes weather, colours and spawns from ("plains"). */
  like?: string;
  /** Biomes and `#tags` it takes patches out of in regular worlds. */
  replaces?: string[];
  /** Share of those it covers, 0 to 1 (0.25). */
  coverage?: number;
  /** Patch size in blocks (256). */
  size?: number;
  temperature?: number;
  downfall?: number;
  /** `"#rrggbb"` values. */
  colors?: { sky?: string; fog?: string; water?: string; waterFog?: string; grass?: string; foliage?: string };
  surface?: { top?: string; under?: string; depth?: number };
  /** One-block plants, each with a chance per column. */
  plants?: { block: string; chance?: number }[];
  /** Custom generators only. */
  height?: number;
  variation?: number;
}

export interface ModOre {
  id: string;
  block: string;
  /** Used where the vein replaces deepslate or tuff. */
  deepslateBlock?: string;
  size?: number;
  veinsPerChunk?: number;
  minY?: number;
  maxY?: number;
  distribution?: "uniform" | "triangle";
  biomes?: string[];
  /** Blocks a vein may replace; left out, the stone kinds. */
  replace?: string[];
  /** false keeps it to custom generators. */
  regularWorlds?: boolean;
}

export interface ModStructure {
  id: string;
  /** A structure block export (.nbt) inside the mod, up to 48 blocks a side. Give this or `blocks`. */
  file?: string;
  blocks?: { layers: string[][]; key: Record<string, string> } | { build: string[] };
  biomes?: string[];
  /** Grid size in chunks (24). */
  spacing?: number;
  /** Smallest gap in chunks (8). */
  separation?: number;
  chance?: number;
  placement?: "surface" | "underground" | "ocean_floor";
  offsetY?: number;
  /** `underground` only. */
  minY?: number;
  maxY?: number;
  /** Empty the structure's box first (true). */
  clear?: boolean;
  regularWorlds?: boolean;
}

/** mod.json `worldgen`. Needs the "worldgen" permission. */
export interface ModWorldgenManifest {
  biomes?: ModBiome[];
  ores?: ModOre[];
  structures?: ModStructure[];
}
/** A setting chosen before the world exists. */
export type WorldOption = Exclude<SettingDefinition, { type: "keybind" } | { type: "button" }>;
export interface ModWorldCustomize {
  /** The layer editor; superflat only. */
  layers?: boolean;
  /** Any overworld biome, or only the listed ones. For superflat, single_biome, caves and floating_islands. */
  biome?: boolean | string[];
  /** Your own settings, read from `game.worldType.options`. */
  options?: WorldOption[];
}

/** An entry of the Game menu (mod.json `games`). */
export interface ModCustomGame {
  id: string; name: string; description?: string; icon?: ModIcon;
  /** Function exported by the server (else common) entry script. */
  entryFunction?: string;
  /** What the menus offer in this game; the first is the default. Omit for every built-in one. */
  gameModes?: (BuiltInGameMode | (string & {}) | ModGameMode)[];
  worldTypes?: (BuiltInWorldType | (string & {}) | ModWorldType)[];
  world?: {
    difficulty?: "peaceful" | "easy" | "normal" | "hard";
    allowCommands?: boolean; seed?: number | string; structures?: boolean; bonusChest?: boolean; borderSize?: number;
    gameRules?: GameRules;
    /** Settings the player cannot change; true for all of them. */
    locked?: true | ("gameMode" | "worldType" | "difficulty" | "allowCommands" | "seed" | "structures" | "bonusChest" | "borderSize" | "gameRules")[];
  };
  /** Shown under Options on Create World; read them from `session.options`. */
  options?: WorldOption[];
}

/** The mod.json fields for custom games. `id`, `name` and `base` are required in the top-level lists. */
export interface ModGameManifest {
  games?: ModCustomGame[];
  /** Added to the menus of regular Minecraft, and usable by id in `games`. */
  gameModes?: ModGameMode[];
  worldTypes?: ModWorldType[];
  /** Load this mod only in worlds that run one of its games. */
  onlyInGames?: boolean;
  /** Biomes, ores and structures the mod adds to world generation. */
  worldgen?: ModWorldgenManifest;
}

// Passed to world.edit.
export interface BlockEdit {
  set(pos: Vec3, block: BlockId): void;
  fill(from: Vec3, to: Vec3, block: BlockId): void;
}

export interface EntitySnapshot {
  readonly id: string;
  readonly type: string;
  readonly position: Vec3;
  readonly health: number;
}

export interface RaycastHit {
  /** The block that was hit. */
  readonly pos: Vec3;
  readonly block: BlockId;
  /** Face that was entered: "west" | "east" | "down" | "up" | "north" | "south". null if the ray started inside the block. */
  readonly face: string | null;
  readonly distance: number;
  /** Exact hit point. */
  readonly point: Vec3;
}

/** The world border (vanilla `WorldBorder`), the same in every dimension. A snapshot: read it again for new values. */
export interface WorldBorderInfo {
  readonly center: { readonly x: number; readonly z: number };
  /** Side length now, in blocks. */
  readonly size: number;
  /** The side length it is moving to; equal to `size` when it is not moving. */
  readonly targetSize: number;
  /** Ticks until it reaches `targetSize`; 0 when it is not moving. */
  readonly remainingTicks: number;
  /** The edges. A position is inside when minX <= x < maxX and minZ <= z < maxZ. */
  readonly minX: number;
  readonly minZ: number;
  readonly maxX: number;
  readonly maxZ: number;
  /** Blocks from the edge at which the screen starts to turn red. */
  readonly warningDistance: number;
  /** Ticks of warning ahead of a moving border. */
  readonly warningTime: number;
  /** Damage per block past the buffer. */
  readonly damagePerBlock: number;
  /** Blocks past the edge before damage starts. */
  readonly damageBuffer: number;
}

// spawnEntity data keys: name (string), health (number), baby (boolean).
// getBlockEntity/setBlockEntityData cover sign, command_block and mob_spawner, plus the block entities your own mod registers
// with registry.registerBlockEntity (see BlockEntityDefinition). Mod block entities are not synced to multiplayer clients yet.
export interface WorldAPI {
  /** The world border; null when the host does not have one. */
  getBorder(): WorldBorderInfo | null;
  /** Whether x and z are inside the world border and +-30,000,000. Height is not checked. */
  isInsideBorder(pos: { x: number; z: number }): boolean;
  /** Where a teleport or spawn at `pos` would end up: clamped to the border, +-30,000,000 and the build height. */
  clampToBounds(pos: Vec3): Vec3;
  getBlock(pos: Vec3): BlockId;
  /** First free Y above the highest non-air block of the column, or null if the chunk is not loaded. */
  getHeight(x: number, z: number): number | null;
  /** Biome id at a position, or null if the chunk is not loaded. */
  getBiome(pos: Vec3): string | null;
  /** Whether the chunk holding this position is currently loaded. */
  isLoaded(pos: Vec3): boolean;
  /**
   * Block-granular raycast through loaded chunks. Skips air and liquids; hits blocks with a
   * collision or outline shape. maxDist defaults to 64 and is capped at 256. Returns null on a miss.
   */
  raycast(from: Vec3, dir: Vec3, maxDist?: number): RaycastHit | null;
  /**
   * Requires permission "world.write". Applied at the end of the tick. False, and nothing is written, when `pos` is outside the
   * world border or the build height. An unknown block id throws.
   */
  setBlock(pos: Vec3, block: BlockId): boolean;
  /**
   * Requires permission "world.write". Batched; at most 1,048,576 blocks per tick. False, and nothing of the batch is written,
   * when any position or fill corner is outside the world border or the build height.
   */
  edit(fn: (e: BlockEdit) => void): boolean;
  /**
   * Requires permission "world.write". The position is clamped like a teleport. Returns the entity's id, or "" when the type
   * is unknown, cannot be spawned, or this script does not simulate the world.
   */
  spawnEntity(entityId: string, pos: Vec3, data?: Record<string, unknown>): string;
  /** Requires permission "world.write". Clamped like a teleport. Returns the entity's id, or "" for an unknown item. */
  spawnItem(itemId: string, pos: Vec3, count?: number): string;
  /**
   * Requires permission "world.write". `power` is capped at 64 (TNT is 4). False, and nothing happens, when `pos` is outside
   * the world border: an explosion is never moved.
   */
  explode(pos: Vec3, power: number, fire?: boolean): boolean;
  playSound(soundId: string, pos: Vec3, volume?: number, pitch?: number): void;
  spawnParticle(particleId: string, pos: Vec3, count?: number): void;
  getEntitiesInBox(min: Vec3, max: Vec3): EntitySnapshot[];
  /**
   * Data of the block entity at pos: the data map of a mod block entity, or the fields of a sign, command block or mob
   * spawner (with a "type" key). Null when there is none.
   */
  getBlockEntity(pos: Vec3): Record<string, any> | null;
  /**
   * Requires permission "world.write". Top-level keys of `data` are merged into the block entity's data; a null value
   * deletes the key. False when there is no block entity at `pos`, the data does not fit it, or `pos` is outside the world
   * border or build height. Works on a mod block entity even when the block was not placed by a player (the record is created if
   * a registered block entity belongs to the block). The data is JSON, at most 64 KB, saved with the world.
   */
  setBlockEntityData(pos: Vec3, data: Record<string, unknown>): boolean;
  /**
   * Item slots at pos: `{id, count}` or null per slot, of a container block (chest, barrel, hopper, furnace...) or of a mod
   * block entity declared with `inventorySize`. Null when pos has neither. A mod block entity has no GUI for its slots.
   */
  getBlockEntityItems(pos: Vec3): Array<{ id: string; count: number } | null> | null;
  /**
   * Requires permission "world.write". Puts an item in a slot (null or count 0 empties it; count is capped at 99). Returns
   * false when pos has no container or mod block entity, the slot is out of range, the item id is unknown, or pos is outside
   * the world border or build height. A block placed with setBlock is there from the next tick.
   */
  setBlockEntityItem(pos: Vec3, slot: number, item: { id: string; count?: number } | null): boolean;
}

// Requires permission "structures". Accepted and kept, but the game does not draw or simulate moving structures yet.
export interface MovingStructure {
  readonly id: string;
  position: Vec3;
  velocity: Vec3;
  rotation: Vec3;
  destroy(): void;
}

export interface StructuresAPI {
  /** Requires permission "structures". */
  create(opts: { origin: Vec3; blocks: { pos: Vec3; block: BlockId }[] }): MovingStructure;
}

// Requires permission "render". Accepted and kept, but the game does not draw mod render passes or portals yet.
export interface RenderPass {
  enabled: boolean;
  remove(): void;
}

export interface PortalEnd {
  dimension: string;
  pos: Vec3;
  normal: Vec3;
  width: number;
  height: number;
}

export interface RenderAPI {
  /** Requires permission "render". */
  addPass(opts: { name: string; stage: "afterOpaque" | "afterTranslucent"; shader: string }): RenderPass;
  portals: {
    /** Requires permission "render". */
    create(a: PortalEnd, b: PortalEnd): { remove(): void };
  };
}

// Persistent per-mod key/value storage. No permission needed. Values must be JSON-serialisable.
// Saved under the world folder and flushed on world save and exit. Keys are at most 256 chars;
// the whole store is capped at 1 MiB and set() throws when a value is not JSON or would exceed it.
export interface StorageAPI {
  get(key: string): any;
  set(key: string, value: unknown): void;
  /** True when the key was there. */
  delete(key: string): boolean;
  keys(): string[];
}

// Registration: "registries" (blocks, items, entities, block entities, recipes, tags, loot
// modifiers) and "commands" (registerCommand).
//
// What works today: block hooks, item hooks, block entities and commands. New block, item and
// entity types are NOT added to the game yet, their properties (hardness, stack size, ...) are not
// applied, entity hooks never run, and recipes, tags and loot modifiers are not applied. Attach
// hooks to existing ids such as "minecraft:stone". Block and item hooks run for the player at the
// host computer, not for LAN guests.
//
// A mod owns its full id and the final segment as namespaces. Bare block, item and
// keybind ids get the short namespace.
// onStep fires for the player standing on the block. onRandomTick is driven by the mod runtime
// (a few random blocks per loaded section near the player). onNeighborChanged is capped per tick.
//
// Commands: permissionLevel is checked when the command runs (singleplayer is level 4 with
// cheats enabled, 0 without). ctx.player is the player who invoked it at call time, and is
// undefined when run from `/execute as <mob>`. blockPos args arrive as {x, y, z}.
// In a world, Settings > Controls > Keyboard lists loaded mods' actions alongside built-in actions.
// Players can rebind, unbind or reset them. Opening a screen or losing focus releases held actions.
//
// Hook return values: BLOCK hooks (onUse/onBreak/onPlace): return true to CANCEL the action.
// ITEM hooks (onUse/onUseOnBlock/onAttackEntity): return true to mark the action HANDLED, which
// skips the default behaviour. Any other return value (false, undefined) lets it proceed.
// onStep/onNeighborChanged/onRandomTick and entity/block-entity hooks ignore the return value.
// Re-registering an id replaces all of its previous hooks.
export interface BlockHookContext {
  readonly block: string;
  readonly pos: Vec3;
  readonly player?: Player;
}

export interface BlockDefinition {
  id: string;
  hardness?: number;
  blastResistance?: number;
  lightEmission?: number;
  lightOpacity?: number;
  occludesFully?: boolean;
  solid?: boolean;
  flammable?: boolean;
  renderLayer?: "opaque" | "cutout" | "translucent";
  /** Return true to cancel the use. */
  onUse?: (ctx: BlockHookContext) => boolean | void;
  /** Return true to cancel the break. */
  onBreak?: (ctx: BlockHookContext) => boolean | void;
  /** Return true to cancel the placement. */
  onPlace?: (ctx: BlockHookContext) => boolean | void;
  onStep?: (ctx: BlockHookContext) => void;
  onNeighborChanged?: (ctx: BlockHookContext) => void;
  onRandomTick?: (ctx: BlockHookContext) => void;
}

export interface ItemHookContext {
  readonly item: string;
  readonly player: Player;
  readonly pos?: Vec3;
}

export interface ItemDefinition {
  id: string;
  maxStackSize?: number;
  durability?: number;
  nutrition?: number;
  saturation?: number;
  toolTier?: string;
  attackDamage?: number;
  attackSpeed?: number;
  /** Return true if handled (skips the default use). */
  onUse?: (ctx: ItemHookContext) => boolean | void;
  /** Return true if handled (skips the default block interaction). */
  onUseOnBlock?: (ctx: ItemHookContext) => boolean | void;
  /** Return true if handled (skips the default attack). */
  onAttackEntity?: (ctx: ItemHookContext) => boolean | void;
}

export interface EntityDefinition {
  id: string;
  width?: number;
  height?: number;
  maxHealth?: number;
  movementSpeed?: number;
  attackDamage?: number;
  onSpawn?: (ctx: Record<string, unknown>) => void;
  onTick?: (ctx: Record<string, unknown>) => void;
  onDamage?: (ctx: Record<string, unknown>) => void;
  onDeath?: (ctx: Record<string, unknown>) => void;
}

/** What every block entity hook receives. */
export interface BlockEntityContext {
  /** Block position. */
  readonly pos: Vec3;
  /** Dimension id, e.g. "minecraft:overworld". */
  readonly dimension: string;
  /** Snapshot of the data map when the hook started. Change it with world.setBlockEntityData(ctx.pos, {...}). */
  readonly data: Record<string, any>;
  /** The `id` of the definition this block entity belongs to. */
  readonly blockEntityId: string;
  /** The block at pos, e.g. "mymod:machine". */
  readonly block: string;
  /** The player who used (onUse) or placed (onPlace) the block. */
  readonly player?: Player;
}

/**
 * A block entity: persistent per-position state (a JSON data map and optional item slots) for blocks of your mod, with hooks.
 * The state is created when a player places one of `blocks`, saved in the world's blockentities.json, dropped when the block is
 * broken (its items fall out) and lives only in singleplayer / the LAN host. It is not synced to multiplayer clients yet.
 * Blocks must come from registry.registerBlock (or be vanilla blocks you attach state to). Hooks are cheap by design: each
 * call has a 50 ms wall-clock limit, all ticks share a budget of about 2 ms per game tick, and a mod that keeps timing out is
 * disabled.
 */
export interface BlockEntityDefinition {
  id: string;
  /** Namespaced block ids that carry this block entity. */
  blocks: string[];
  /** Game ticks between onTick calls. Default 1, minimum 1. */
  tickInterval?: number;
  /** Number of persisted item slots (0-128, default 0). Read/write them with world.getBlockEntityItems / setBlockEntityItem. */
  inventorySize?: number;
  /** Every tickInterval ticks while the block is loaded within 128 blocks of the player. */
  onTick?: (ctx: BlockEntityContext) => void;
  /** Right-click on the block (not while sneaking with an item). Return true if handled (skips the default handling). */
  onUse?: (ctx: BlockEntityContext) => boolean | void;
  /** After a player placed the block and its state was created. */
  onPlace?: (ctx: BlockEntityContext) => void;
  /** As the block is broken, before its state and items are removed (the return value is ignored). */
  onBreak?: (ctx: BlockEntityContext) => void;
  /** Once per session for an existing block entity, the first time it is found loaded (world load, chunk load). */
  onLoad?: (ctx: BlockEntityContext) => void;
}

export interface RecipeDefinition {
  id: string;
  type: "shaped" | "shapeless" | "smelting" | "blasting" | "smoking" | "stonecutting" | "smithing";
  pattern?: string[];
  key?: Record<string, string>;
  ingredients?: string[];
  input?: string;
  result: { id: string; count?: number };
  experience?: number;
  cookingTime?: number;
}

export interface TagDefinition {
  kind: "blocks" | "items" | "entities";
  id: string;
  values: string[];
  replace?: boolean;
}

export interface LootModifierDefinition {
  id: string;
  target: string;
  add?: { id: string; count?: number }[];
  remove?: string[];
}

export interface CommandDefinition {
  name: string;
  description?: string;
  permissionLevel?: number;
  args?: {
    name: string;
    /** item and block return namespaced IDs. greedyString must come last. */
    type: "string" | "int" | "float" | "bool" | "player" | "blockPos" | "greedyString" | "item" | "block" | "choice";
    optional?: boolean;
    /** Accepted words for choice, extra tab completions for other types. */
    suggestions?: string[];
    /** Inclusive limits for int and float. */
    min?: number;
    max?: number;
  }[];
  execute: (ctx: { player?: Player; args: Record<string, any> }) => void;
}

export interface KeybindDefinition {
  /** Bare ids use the mod's short namespace. Keep the id stable to preserve player overrides. */
  id: string;
  label: string;
  /** A key name such as "G", "Space" or "F5". Unknown names start unbound. */
  defaultKey: string;
  category?: string;
  onPress?: () => void;
  onRelease?: () => void;
}

export interface KeybindsAPI {
  /** Adds an action to Controls > Keyboard and returns its namespaced ID. An omitted or null default starts unbound.
   * Registering the same ID again replaces its callbacks and keeps the player's saved binding. */
  register(def: Omit<KeybindDefinition, "defaultKey"> & { defaultKey?: string | null }): string;
}

export interface RegistryAPI {
  /** Requires permission "registries". */
  registerBlock(def: BlockDefinition): void;
  /** Requires permission "registries". */
  registerItem(def: ItemDefinition): void;
  /** Requires permission "registries". */
  registerEntity(def: EntityDefinition): void;
  /** Requires permission "registries". */
  registerBlockEntity(def: BlockEntityDefinition): void;
  /** Requires permission "registries". */
  registerRecipe(def: RecipeDefinition): void;
  /** Requires permission "registries". */
  registerTag(def: TagDefinition): void;
  /** Requires permission "registries". */
  registerLootModifier(def: LootModifierDefinition): void;
  /** Requires permission "commands". */
  registerCommand(def: CommandDefinition): void;
}

// Requires permission "events" (events.on). events.emit needs no permission.
// Listeners run in priority order (highest first). Call e.cancel() on a CancellableEvent to
// cancel it and skip later listeners. Mutating payload fields (e.g. amount,
// drops) is read back by the game.
export type EventPriority = "highest" | "high" | "normal" | "low" | "lowest";

export interface CancellableEvent {
  readonly isCancelled: boolean;
  cancel(): void;
}

// Event semantics. These run where the world is simulated (singleplayer and the LAN host). Block,
// item and attack events are for the player at that computer; LAN guests raise chatMessage and
// commandExecute, and playerJoin, playerLeave and playerDeath on game.on.
//  - entityID on entityDamage/entityDeath is the entity TYPE id ("minecraft:zombie"; the player is
//    "minecraft:player"). playerAttack.targetID is the instance id of the target.
//  - entityDamage.amount is writable; cancel() negates the hit. source is the damage kind string.
//  - blockBreak.drops is writable and applies when the break would drop items. cancel() keeps the block.
//  - blockInteract/itemUse hand is "main_hand".
//  - chatMessage.message is writable. commandExecute.command has no leading slash.
//  - Game events (game.on): tick, playerJoin, playerLeave, playerDeath, advancementGranted,
//    blockBroken, gameStart, blocksChanged, chunksLoaded, chunksUnloaded.
//  - chunkDecorate and renderFrame can be listened for but are never sent yet.
// entitySpawn runs before local natural and explicit mob spawns. Cancelling it prevents insertion.
// Saved mobs, dimension transfers and spawns inside another entity callback bypass this event.
export interface BusEvents {
  blockBreak: CancellableEvent & { player: Player; pos: Vec3; block: BlockId; drops: { id: string; count: number }[] };
  blockPlace: CancellableEvent & { player: Player; pos: Vec3; block: BlockId };
  blockInteract: CancellableEvent & { player: Player; pos: Vec3; block: BlockId; hand: string };
  itemUse: CancellableEvent & { player: Player; item: string; hand: string };
  entitySpawn: CancellableEvent & { entityID: string; pos: Vec3; dimension: string };
  entityDamage: CancellableEvent & { entityID: string; source: string; amount: number };
  entityDeath: { entityID: string; source: string; drops: { id: string; count: number }[] };
  playerAttack: CancellableEvent & { player: Player; targetID: string; damage: number };
  chatMessage: CancellableEvent & { player: Player; message: string };
  commandExecute: CancellableEvent & { player?: Player; command: string };
  chunkDecorate: { chunkX: number; chunkZ: number; dimension: string };
  renderFrame: { dt: number; partialTick: number };
  /** Gameplay keyboard edges. Modifier bits are Shift 1, Control (also Command on Mac) 2 and Alt 4.
   * Cancelling suppresses mod callbacks for this edge, leaving built-in controls unaffected.
   * A cancelled press skips its matching onRelease. */
  keyInput: CancellableEvent & { key: string; action: "press" | "release"; modifiers: number };
}

export interface EventBusAPI {
  /** Requires permission "events". */
  on<K extends keyof BusEvents>(event: K, fn: (e: BusEvents[K]) => void, priority?: EventPriority): Unsubscribe;
  on(event: string, fn: (e: CancellableEvent & { data?: any }) => void, priority?: EventPriority): Unsubscribe;
  emit(event: string, data?: unknown): void;
}

// Requires permission "network" for every call below.
// LAN peers must register the same channel under the same mod ID. The server supplies senderId.
// A packet handler that sends on its own channel is cut off after 8 nested deliveries.
export interface NetworkAPI {
  registerChannel(channelId: string): void;
  sendToServer(channelId: string, data: unknown): void;
  sendToPlayer(player: Player | string, channelId: string, data: unknown): void;
  broadcast(channelId: string, data: unknown): void;
  onPacket(channelId: string, fn: (ctx: { channel: string; data: any; senderId?: string }) => void): Unsubscribe;
}

// Requires permission "worldgen" for every call below. Neither call changes the world yet:
// use mod.json `worldgen` and `worldTypes[].generator`.
export interface WorldgenAPI {
  /** Recorded, but the generator does not apply it yet. Use mod.json `worldgen` to add biomes, ores and structures. */
  modifyBiomes(def: {
    id: string;
    biomes: string[];
    addFeatures?: string[];
    removeFeatures?: string[];
    addSpawns?: string[];
  }): void;
  /** Recorded, but never called yet. */
  onChunkDecorate(fn: (ctx: { chunkX: number; chunkZ: number; dimension: string }) => void): void;
}

declare global {
  // `console` is declared so that it merges with the one in lib.dom or @types/node when a project has them,
  // instead of "Cannot redeclare block-scoped variable 'console'".
  /** The mod log (log = info, warn, error). Arguments are turned into text and joined by spaces. */
  interface Console {
    log(...args: unknown[]): void;
    warn(...args: unknown[]): void;
    error(...args: unknown[]): void;
  }
  var console: Console;
  const game: Game;
  const ui: UIKit;
  const world: WorldAPI;
  const storage: StorageAPI;
  const structures: StructuresAPI;
  const render: RenderAPI;
  const registry: RegistryAPI;
  const events: EventBusAPI;
  const net: NetworkAPI;
  const worldgen: WorldgenAPI;
}
