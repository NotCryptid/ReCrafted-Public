// The key and the on-screen note live on the client; the server does the felling.
import { TOGGLE, SYNC, STATE } from "../Common/channels.js";

const off = ui.state(false);
ui.hud.show(ui.column({ padding: 4 }, () => off.value && [ui.text("Timber: off")]), { anchor: "top-right" });

net.registerChannel(TOGGLE);
net.registerChannel(SYNC);
net.registerChannel(STATE);
net.onPacket(STATE, ({ data }) => off.value = !data.on);
net.sendToServer(SYNC, {});

game.keybinds.register({
  id: "toggle",
  label: "Turn Timber on or off",
  category: "Timber",
  defaultKey: "K",
  onPress: () => net.sendToServer(TOGGLE, {}),
});
