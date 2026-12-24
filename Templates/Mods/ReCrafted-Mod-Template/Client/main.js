/// <reference path="../types/recrafted.d.ts" />
// Runs on the player's own window: HUD, keys and settings.

const tab = game.settings.registerTab({ id: "main", title: "My Mod" });
tab.add({ type: "toggle", id: "hud", label: "Show label", default: true, onChange: (on) => visible.value = on });
tab.add({ type: "text", id: "label", label: "Label text", maxLength: 24, default: "My Mod", onChange: (text) => label.value = text });

const visible = ui.state(game.settings.get("hud"));
const label = ui.state(game.settings.get("label"));

ui.hud.show(ui.column({ padding: 4 }, () => visible.value && [ui.text(label)]), { anchor: "top-left" });

game.keybinds.register({
  id: "toggle_label",
  label: "Show or hide the label",
  category: "My Mod",
  defaultKey: "H",
  onPress: () => game.settings.set("hud", !game.settings.get("hud")),
});
