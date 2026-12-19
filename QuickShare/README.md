# Quick Share

Send and receive files, links and text between your Linux desktop and Android phones with Quick Share (formerly Nearby Share), from the Dux Shell bar. It's a small Python port of the protocol as [NearDrop](https://github.com/grishka/NearDrop) implements it: no app to install, no build step.

![Quick Share popout](assets/screenshot.png)

## Using it

- **Receiving**: while the toggle is on, this computer shows up in Android's Quick Share sheet. An incoming share shows a notification and a card in the popout with the sender, the files and a PIN to compare with the phone; Accept or Decline from either place. Files go to your Downloads folder and never overwrite existing ones. Links and text are copied to the clipboard; links get an Open button.
- **Sending**: open the popout to look for nearby devices, then click one to pick files. You can also drop files on the pill and then pick the device, or send your clipboard text with the paste button.
- The pill dims when you're hidden, turns amber while a share waits for your answer, and shows the progress while files move.

Phones only show up while they are discoverable: on Android, open Quick Share and set visibility to *Everyone* (or *Your devices* if they're signed into the same account), on the same Wi-Fi as the computer.

## Known limitations

Discovery is unreliable on Android's side, in both directions; RQuickShare behaves the same on the same hardware. Android looks for computers in short bursts and doesn't always pick up the announcement.

- If the phone doesn't list this computer, turn visibility off and on again in the popout, or reopen the phone's share sheet.
- If the computer doesn't list the phone, turn the phone's Quick Share visibility off and on again.

Once both see each other, transfers work in both directions.

## Install

Add the registry `https://github.com/oscarrc/0xRC-dux-plugins.git` in Settings → Plugins → Manage Registries, then install **Quick Share** from the plugin browser (or `dms plugins install quickShare`) and add it to your bar.

Needs `python3`, `python-cryptography`, `python-gobject`, `avahi` with the daemon running, and `bluez` (`bluetoothctl`) with Bluetooth on. Android only starts its Wi-Fi discovery after it sees a Bluetooth beacon, which the widget sends while the popout is open.

Sending works through a firewall as is. To receive, the phone has to reach the computer on TCP port 45632, so a firewall must allow it. With ufw, limited to your home network (adjust the subnet):

```sh
sudo ufw allow from 192.168.0.0/24 to any port 45632 proto tcp
# phones often connect over IPv6: allow your LAN's IPv6 prefix (see `ip -6 route`) and link-local too
sudo ufw allow from fd00::/8 to any port 45632 proto tcp
sudo ufw allow from fe80::/10 to any port 45632 proto tcp
```

ufw already lets mDNS discovery through by default.

## Settings

- **Visible to nearby devices**: same as the popout toggle. Sending works either way.
- **Search nearby devices**: same as the switch at the bottom of the popout. Off stops Wi-Fi discovery and the Bluetooth beacon; receiving still works.
- **Device name**: what phones see. Empty uses the hostname.
- **Save received files to**: empty uses your XDG Downloads folder.

## How it works

`quickshare.py` runs one background service per session, shared by every bar the widget is on. It listens on TCP port 45632 (or any free port if that one's taken; set `QUICKSHARE_PORT` to change it), advertises itself with `avahi-publish-service`, finds devices with `avahi-browse` (ignoring services published by this computer), and talks the Quick Share protocol: UKEY2 key exchange, then AES-256-CBC with HMAC-SHA256 for every frame. Each widget connects through `quickshare.py client`, which starts the service when needed; the service stops 30 seconds after the last widget goes away.

While visible, it also advertises over Bluetooth Low Energy the way Google's own Quick Share for Windows does (a Nearby Connections advertisement, service `0xFEF3`, as an extended advertisement), since phones look for computers mainly over Bluetooth. The advertisement carries the computer's Bluetooth address, and the plugin registers Nearby's RFCOMM service with BlueZ (through D-Bus, which is what `python-gobject` is for): a phone that's sharing often drops off Wi-Fi, and then connects over Bluetooth instead. Without PyGObject only Wi-Fi connections are accepted.

Files come in over Wi-Fi LAN or Bluetooth (slow: no upgrade to Wi-Fi Direct), and go out over Wi-Fi LAN only. Wi-Fi credentials can't be received.

## Development

```sh
python3 QuickShare/test/test_quickshare.py
```

The tests cover the protobuf encoding, the names and PIN, and full transfers between two instances over 127.0.0.1 (a file, a declined share, a link).

## Credits

- Protocol: [NearDrop](https://github.com/grishka/NearDrop) by Grigory Kozhemyakin (Unlicense), and its protocol notes.
- Logo: Quick Share icon from [Dashboard Icons](https://github.com/homarr-labs/dashboard-icons) (Apache-2.0), reduced to its arrow glyph. Quick Share is a trademark of Google and Samsung; this project isn't affiliated with them.
