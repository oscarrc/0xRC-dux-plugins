#!/usr/bin/env python3
"""Self-checks for quickshare.py: protobuf, names, and a full loopback
transfer (both protocol sides talking over 127.0.0.1).

    python3 QuickShare/test/test_quickshare.py
"""
import asyncio
import os
import sys
import tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import quickshare as qs  # noqa: E402


def test_protobuf():
    msg = qs.pb((1, 5), (2, b"hi"), (3, "é"), (4, -2), (5, [1, 2]), (6, None), (7, True))
    d = qs.unpb(msg)
    assert d[1] == [5] and d[2] == [b"hi"] and d[3] == ["é".encode()]
    assert qs.int64(d[4][0]) == -2 and d[5] == [1, 2] and 6 not in d and d[7] == [1]
    try:
        qs.unpb(b"\x0a\x05ab")
        raise AssertionError("truncated message accepted")
    except ValueError:
        pass


def test_names():
    assert qs.parse_service_name(qs.service_name("Ab12")) == "Ab12"
    assert qs.parse_service_name("not-ours") is None
    info = qs.parse_endpoint_info(qs.endpoint_info("Pixel 9", 1))
    assert info == {"type": 1, "name": "Pixel 9"}
    assert qs.safe_name("../../etc/passwd") == "passwd" and qs.safe_name("..") == "file"
    assert qs.safe_name("a\\b.txt") == "b.txt"
    n = qs.b64e(qs.endpoint_info("Phone", 1))
    line = f"=;wlan0;IPv4;{qs.service_name('Zz99')};{qs.SERVICE_TYPE};local;phone.local;192.168.1.7;40123;\"n={n}\"\n"
    assert qs.parse_browse_line(line) == {"id": "Zz99", "name": "Phone", "type": 1, "host": "192.168.1.7", "port": 40123}
    assert qs.parse_browse_line(line.replace("IPv4", "IPv6")) is None
    assert qs.parse_browse_line(f"-;wlan0;IPv4;{qs.service_name('Zz99')};{qs.SERVICE_TYPE};local\n") == {"id": "Zz99", "lost": True}


def test_ble_advertisement():
    # Field by field, as google/nearby's BleAdvertisement parsers read it.
    info = qs.endpoint_info("framework")
    adv = qs.nearby_ble_advertisement("Ab12", info)
    assert adv[0] == 0x48 and adv[1:4] == bytes.fromhex("fc9f5e")  # medium v2, socket v2, not fast
    size = int.from_bytes(adv[4:8], "big")
    inner, token = adv[8:8 + size], adv[8 + size:]
    assert len(token) == 2
    assert inner[0] == 0x23 and inner[1:4] == bytes.fromhex("fc9f5e") and inner[4:8] == b"Ab12"
    assert inner[8] == len(info) and inner[9:9 + len(info)] == info
    assert inner[9 + len(info):] == bytes(6) + b"\x00\x00"  # MAC, UWB length, extra field
    mac = bytes.fromhex("acf23caf1110")
    assert qs.nearby_ble_advertisement("Ab12", info, mac)[8 + 9 + len(info):][:6] == mac
    assert qs.RFCOMM_UUID == "a82efa21-ae5c-3dde-9bbc-f16da7b16c5a"
    assert len(adv) <= 251  # fits one extended advertisement


def test_pin():
    # NearDrop treats key bytes as signed; 0xff must count as -1.
    assert qs.pin_code(bytes([0xff])) == "0001"
    assert qs.pin_code(bytes([1, 1])) == "0032"


async def loopback(accept, text=None):
    """Daemon B sends to daemon A over 127.0.0.1; returns A's and B's last transfer."""
    tmp = tempfile.mkdtemp()
    src = os.path.join(tmp, "src")
    dest = os.path.join(tmp, "dest")
    os.makedirs(src)
    payload = os.urandom(qs.CHUNK * 2 + 123)
    with open(os.path.join(src, "photo.jpg"), "wb") as f:
        f.write(payload)

    a, b = qs.Daemon(), qs.Daemon()
    a.visible, a.downloads, a.name, b.name = True, dest, "Receiver", "Sender"
    os.makedirs(dest)
    with open(os.path.join(dest, "photo.jpg"), "wb") as f:
        f.write(b"existing")  # must not be overwritten

    async def answer(t):
        a.answer(t["id"], accept)
    a.ask_notification = answer
    server = await asyncio.start_server(a.on_connection, "127.0.0.1", 0)
    b.known["Rcv1"] = {"id": "Rcv1", "name": "Receiver", "host": "127.0.0.1", "port": server.sockets[0].getsockname()[1]}
    await b.send("Rcv1", [] if text else [os.path.join(src, "photo.jpg")], text)
    for _ in range(50):
        ta = next(iter(a.transfers.values()), None)
        if ta and ta["state"] not in ("connecting", "asking", "receiving"):
            break
        await asyncio.sleep(0.05)
    server.close()
    tb = next(iter(b.transfers.values()))
    return ta, tb, payload, dest


def test_loopback():
    qs.copy_to_clipboard = lambda text: copied.append(text)
    qs.notify_done = lambda t: None
    copied = []

    ta, tb, payload, dest = asyncio.run(loopback(True))
    assert tb["state"] == "done", tb
    assert ta["state"] == "done", ta
    assert ta["pin"] == tb["pin"] and len(ta["pin"]) == 4
    assert ta["peer"] == "Sender"
    assert ta["paths"] == [os.path.join(dest, "photo (1).jpg")]
    assert open(ta["paths"][0], "rb").read() == payload
    assert open(os.path.join(dest, "photo.jpg"), "rb").read() == b"existing"

    ta, tb, _, dest = asyncio.run(loopback(False))
    assert tb["state"] == "rejected" and ta["state"] == "rejected", (ta, tb)
    assert sorted(os.listdir(dest)) == ["photo.jpg"]

    ta, tb, _, _ = asyncio.run(loopback(True, text="https://example.com/a?b=1"))
    assert tb["state"] == "done" and ta["state"] == "done", (ta, tb)
    assert copied == ["https://example.com/a?b=1"] and ta["text"] == "https://example.com/a?b=1"


def main():
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            fn()
            print("ok", name)


if __name__ == "__main__":
    main()
