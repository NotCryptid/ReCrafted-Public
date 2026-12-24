// The client side draws the HUD and reads keys. It asks the server to do things.
import { GO, SYNC, HOME } from "../Common/channels.js";

const tab = game.settings.registerTab({ id: "main", title: "Homes" });
tab.add({ type: "toggle", id: "hud", label: "Show home on screen", default: true, onChange: (on) => visible.value = on });

const visible = ui.state(game.settings.get("hud"));
const line = ui.state("");

ui.hud.show(ui.column({ padding: 4 }, () => visible.value && line.value && [ui.text(line)]), { anchor: "top-left" });

net.registerChannel(GO);
net.registerChannel(SYNC);
net.registerChannel(HOME);
net.onPacket(HOME, ({ data }) => {
  line.value = `Home: ${Math.floor(data.x)} ${Math.floor(data.y)} ${Math.floor(data.z)}`;
});
net.sendToServer(SYNC, {});

game.keybinds.register({
  id: "go_home",
  label: "Go home",
  category: "Homes",
  defaultKey: "J",
  onPress: () => net.sendToServer(GO, {}),
});
