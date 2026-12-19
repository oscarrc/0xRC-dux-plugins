#!/usr/bin/env python3
"""Quick Share (Nearby Share) for Linux, receive and send over Wi-Fi LAN.

A Python port of the protocol as implemented by NearDrop
(https://github.com/grishka/NearDrop, Unlicense). Needs python3,
python-cryptography, avahi (avahi-publish-service, avahi-browse) and,
for finding Android devices, bluetoothctl.

  quickshare.py daemon    the shared service (one per user session)
  quickshare.py client    relays JSON lines between stdin/stdout and the daemon,
                          starting the daemon if needed (used by the widget)
"""
import asyncio
import base64
import fcntl
import hashlib
import hmac
import json
import os
import random
import re
import shutil
import signal
import socket
import string
import struct
import subprocess
import sys
import threading
import time
import uuid

from cryptography.hazmat.primitives import hashes, padding
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

SERVICE_TYPE = "_FC9F5ED42C8A._tcp"
MAX_FRAME = 5 * 1024 * 1024
CHUNK = 512 * 1024
# Fixed so a firewall can allow it (ufw allow 45632/tcp).
PORT = int(os.environ.get("QUICKSHARE_PORT", "45632"))
CONSENT_TIMEOUT = 90
HANDSHAKE_TIMEOUT = 30
RUNTIME = os.environ.get("XDG_RUNTIME_DIR") or f"/tmp/quickshare-{os.getuid()}"
SOCKET_PATH = os.path.join(RUNTIME, "quickshare.sock")

# ---------------------------------------------------------------- protobuf
# Hand-rolled: messages are encoded from (field, value) pairs and decoded to
# {field: [values]}, varints as int and length-delimited fields as bytes.


def _varint(n):
    if n < 0:
        n += 1 << 64
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def pb(*fields):
    out = bytearray()
    for num, val in fields:
        for v in val if isinstance(val, list) else [val]:
            if v is None:
                continue
            if isinstance(v, (bool, int)):
                out += _varint(num << 3) + _varint(int(v))
            else:
                if isinstance(v, str):
                    v = v.encode()
                out += _varint(num << 3 | 2) + _varint(len(v)) + v
    return bytes(out)


def unpb(buf):
    fields, i, n = {}, 0, len(buf)

    def varint():
        nonlocal i
        shift = result = 0
        while True:
            if i >= n or shift > 63:
                raise ValueError("bad varint")
            b = buf[i]
            i += 1
            result |= (b & 0x7F) << shift
            if not b & 0x80:
                return result
            shift += 7

    while i < n:
        key = varint()
        num, wt = key >> 3, key & 7
        if wt == 0:
            val = varint()
        elif wt == 2:
            ln = varint()
            if i + ln > n:
                raise ValueError("truncated field")
            val, i = bytes(buf[i:i + ln]), i + ln
        elif wt in (1, 5):
            ln = 8 if wt == 1 else 4
            val, i = bytes(buf[i:i + ln]), i + ln
        else:
            raise ValueError(f"wire type {wt}")
        fields.setdefault(num, []).append(val)
    return fields


def g(msg, num, default=None):
    v = msg.get(num)
    return v[0] if v else default


def gm(msg, num):
    """Sub-message field, decoded (empty dict when absent)."""
    v = g(msg, num)
    return unpb(v) if isinstance(v, bytes) else {}


def int64(v):
    return v - (1 << 64) if v >= 1 << 63 else v


# Field numbers, from NearDrop's .proto files.
OFF_CONNECTION_REQUEST, OFF_CONNECTION_RESPONSE, OFF_PAYLOAD, OFF_KEEP_ALIVE, OFF_DISCONNECT = 1, 2, 3, 5, 6
SH_INTRODUCTION, SH_RESPONSE, SH_PAIRED_KEY_ENCRYPTION, SH_PAIRED_KEY_RESULT, SH_CANCEL = 1, 2, 3, 4, 6
UKEY_ALERT, UKEY_CLIENT_INIT, UKEY_SERVER_INIT, UKEY_CLIENT_FINISH = 1, 2, 3, 4
P256_SHA512 = 100
PAYLOAD_BYTES, PAYLOAD_FILE = 1, 2
ACCEPT, REJECT, NOT_ENOUGH_SPACE, UNSUPPORTED, TIMED_OUT = 1, 2, 3, 4, 5
TEXT_URL = 2


def offline(type_, field=None, body=b""):
    v1 = [(1, type_)] + ([(field, body)] if field else [])
    return pb((1, 1), (2, pb(*v1)))


def sharing(type_, field=None, body=b""):
    v1 = [(1, type_)] + ([(field, body)] if field else [])
    return pb((1, 1), (2, pb(*v1)))


def connection_response():
    # status 0, response ACCEPT, os_info APPLE (as NearDrop; LINUX=100 is a Google test value)
    return offline(OFF_CONNECTION_RESPONSE, 3, pb((1, 0), (3, 1), (4, pb((1, 4)))))


def paired_key_encryption():
    return sharing(SH_PAIRED_KEY_ENCRYPTION, 4, pb((1, os.urandom(72)), (2, os.urandom(6))))


def paired_key_result():
    return sharing(SH_PAIRED_KEY_RESULT, 5, pb((1, 3)))  # UNABLE


# ---------------------------------------------------------------- endpoints


def b64e(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def b64d(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def endpoint_info(name, device_type=3):
    nb = name.encode()[:255]
    return bytes([device_type << 1]) + os.urandom(16) + bytes([len(nb)]) + nb


def parse_endpoint_info(b):
    if len(b) < 17:
        return None
    info = {"type": (b[0] & 7) >> 1, "name": None}
    if not b[0] & 0x10 and len(b) >= 18:
        ln = b[17]
        info["name"] = b[18:18 + ln].decode(errors="replace")
    return info


def service_name(endpoint_id):
    return b64e(b"\x23" + endpoint_id.encode() + b"\xfc\x9f\x5e\x00\x00")


def parse_service_name(name):
    try:
        b = b64d(name)
    except Exception:
        return None
    if len(b) < 8 or b[0] != 0x23 or b[5:8] != b"\xfc\x9f\x5e":
        return None
    return b[1:5].decode(errors="replace")


# ---------------------------------------------------------------- crypto


def hkdf(ikm, salt, info, length=32):
    return HKDF(hashes.SHA256(), length, salt, info).derive(ikm)


def _signed(n):
    return n.to_bytes(n.bit_length() // 8 + 1, "big")  # protobuf BigInteger style


def encode_public_key(priv):
    nums = priv.public_key().public_numbers()
    return pb((1, 1), (2, pb((1, _signed(nums.x)), (2, _signed(nums.y)))))


def decode_public_key(raw):
    k = gm(unpb(raw), 2)
    x, y = g(k, 1), g(k, 2)
    if not x or not y:
        raise ProtocolError("missing peer key")
    return ec.EllipticCurvePublicNumbers(
        int.from_bytes(x[-32:], "big"), int.from_bytes(y[-32:], "big"), ec.SECP256R1()
    ).public_key()


def pin_code(auth):
    h, m = 0, 1
    for b in auth:
        b = b - 256 if b > 127 else b
        h = h + b * m
        h = -(-h % 9973) if h < 0 else h % 9973  # Swift/Java remainder keeps the sign
        m = (m * 31) % 9973
    return f"{abs(h):04d}"


D2D_SALT = hashlib.sha256(b"D2D").digest()
SMSG_SALT = hashlib.sha256(b"SecureMessage").digest()


def derive_keys(priv, peer_pub, client_init, server_init):
    """Returns (pin, keys) where keys maps client/server to (aes, hmac)."""
    k = hashlib.sha256(priv.exchange(ec.ECDH(), peer_pub)).digest()
    info = client_init + server_init
    auth = hkdf(k, b"UKEY2 v1 auth", info)
    nxt = hkdf(k, b"UKEY2 v1 next", info)
    keys = {}
    for side in ("client", "server"):
        d2d = hkdf(nxt, D2D_SALT, side.encode())
        keys[side] = (hkdf(d2d, SMSG_SALT, b"ENC:2"), hkdf(d2d, SMSG_SALT, b"SIG:1"))
    return pin_code(auth), keys


class ProtocolError(Exception):
    pass


class PeerCancelled(Exception):
    pass


# ---------------------------------------------------------------- connection


class Connection:
    """One TCP session, either side. Plaintext until set_keys()."""

    def __init__(self, reader, writer, server):
        self.r, self.w, self.server = reader, writer, server
        self.keys = None
        self.send_seq = self.recv_seq = 0
        self.sharing_frames = asyncio.Queue()
        self.buffers = {}
        self.on_file_chunk = None  # (header, chunk) -> None
        self.text_ids = set()
        self.texts = {}
        self.reader_task = None

    async def read_raw(self):
        (ln,) = struct.unpack(">I", await self.r.readexactly(4))
        if ln > MAX_FRAME:
            raise ProtocolError(f"frame too large ({ln})")
        return await self.r.readexactly(ln)

    def write_raw(self, data):
        self.w.write(struct.pack(">I", len(data)) + data)

    def set_keys(self, keys):
        mine, theirs = ("server", "client") if self.server else ("client", "server")
        self.enc, self.send_mac = keys[mine]
        self.dec, self.recv_mac = keys[theirs]
        self.keys = keys
        self.reader_task = asyncio.ensure_future(self._reader())

    def send(self, frame):
        self.send_seq += 1
        d2d = pb((1, frame), (2, self.send_seq))
        iv = os.urandom(16)
        p = padding.PKCS7(128).padder()
        e = Cipher(algorithms.AES(self.enc), modes.CBC(iv)).encryptor()
        body = e.update(p.update(d2d) + p.finalize()) + e.finalize()
        header = pb((1, 1), (2, 2), (5, iv), (6, pb((1, 13), (2, 1))))
        hb = pb((1, header), (2, body))
        self.write_raw(pb((1, hb), (2, hmac.new(self.send_mac, hb, "sha256").digest())))

    def send_bytes_payload(self, data, pid=None):
        pid = random.getrandbits(63) if pid is None else pid
        header = pb((1, pid), (2, PAYLOAD_BYTES), (3, len(data)), (4, False))
        self.send(offline(OFF_PAYLOAD, 4, pb((1, 1), (2, header), (3, pb((1, 0), (2, 0), (3, data))))))
        self.send(offline(OFF_PAYLOAD, 4, pb((1, 1), (2, header), (3, pb((1, 1), (2, len(data)))))))

    def send_sharing(self, frame):
        self.send_bytes_payload(frame)

    async def disconnect(self):
        # Half-close and let the peer hang up: closing with unread data sends a
        # reset, and the peer may then drop data it hasn't processed yet.
        try:
            if self.keys:
                self.send(offline(OFF_DISCONNECT, 7, b""))
            await self.w.drain()
            self.w.write_eof()
            if self.reader_task and self.reader_task is not asyncio.current_task():
                await asyncio.wait_for(asyncio.shield(self.reader_task), 10)
        except Exception:
            pass
        self.close()

    def close(self):
        if self.reader_task and self.reader_task is not asyncio.current_task():
            self.reader_task.cancel()
        self.w.close()

    def _decrypt(self, raw):
        sm = unpb(raw)
        hb, sig = g(sm, 1), g(sm, 2)
        if not hb or not sig or not hmac.compare_digest(hmac.new(self.recv_mac, hb, "sha256").digest(), sig):
            raise ProtocolError("bad signature")
        hbm = unpb(hb)
        iv = g(unpb(g(hbm, 1, b"")), 5)
        d = Cipher(algorithms.AES(self.dec), modes.CBC(iv)).decryptor()
        u = padding.PKCS7(128).unpadder()
        d2d = unpb(u.update(d.update(g(hbm, 2, b"")) + d.finalize()) + u.finalize())
        self.recv_seq += 1
        if g(d2d, 2) != self.recv_seq:
            raise ProtocolError("wrong sequence number")
        return unpb(g(d2d, 1, b""))

    async def _reader(self):
        """Reads every encrypted frame: answers keep-alives, assembles bytes
        payloads into sharing frames, hands file chunks to on_file_chunk."""
        try:
            while True:
                frame = self._decrypt(await self.read_raw())
                v1 = gm(frame, 2)
                t = g(v1, 1)
                if t == OFF_KEEP_ALIVE:
                    if not g(gm(v1, 6), 1):
                        self.send(offline(OFF_KEEP_ALIVE, 6, pb((1, True))))
                elif t == OFF_DISCONNECT:
                    raise ConnectionError("peer disconnected")
                elif t == OFF_PAYLOAD:
                    pt = gm(v1, 4)
                    header, chunk = gm(pt, 2), gm(pt, 3)
                    pid = int64(g(header, 1, 0))
                    if g(header, 2) == PAYLOAD_FILE:
                        if not self.on_file_chunk:
                            raise ProtocolError("unexpected file data")
                        self.on_file_chunk(pid, header, chunk)
                        continue
                    if g(header, 3, 0) > MAX_FRAME:
                        raise ProtocolError("payload too large")
                    buf = self.buffers.setdefault(pid, bytearray())
                    if g(chunk, 2, 0) != len(buf):
                        raise ProtocolError("bad payload offset")
                    buf += g(chunk, 3, b"")
                    if len(buf) > MAX_FRAME:
                        raise ProtocolError("payload too large")
                    if g(chunk, 1, 0) & 1:
                        data = bytes(self.buffers.pop(pid))
                        if pid in self.text_ids:
                            self.texts[pid] = data
                            if self.on_file_chunk:
                                self.on_file_chunk(pid, None, None)
                        else:
                            await self.sharing_frames.put(unpb(data))
                await self.w.drain()
        except asyncio.CancelledError:
            raise
        except Exception as e:
            await self.sharing_frames.put(e)

    async def next_sharing(self, expect=None, timeout=HANDSHAKE_TIMEOUT):
        item = await asyncio.wait_for(self.sharing_frames.get(), timeout)
        if isinstance(item, Exception):
            raise item
        v1 = gm(item, 2)
        t = g(v1, 1)
        if t == SH_CANCEL:
            raise PeerCancelled()
        if expect is not None and t != expect:
            raise ProtocolError(f"expected sharing frame {expect}, got {t}")
        return v1


# ---------------------------------------------------------------- handshakes


async def server_handshake(conn):
    """Receiver side, up to the encrypted channel. Returns (peer info, pin)."""
    req = gm(gm(unpb(await conn.read_raw()), 2), 2)
    peer = parse_endpoint_info(g(req, 6, b"")) or {}
    peer["name"] = peer.get("name") or g(req, 2, b"").decode(errors="replace") or "Unknown device"

    client_init = await conn.read_raw()
    msg = unpb(client_init)
    if g(msg, 1) != UKEY_CLIENT_INIT:
        raise ProtocolError("expected ClientInit")
    ci = unpb(g(msg, 2, b""))
    commitment = None
    for c in ci.get(3, []):
        c = unpb(c)
        if g(c, 1) == P256_SHA512:
            commitment = g(c, 2)
    if commitment is None:
        raise ProtocolError("no P256 commitment")

    priv = ec.generate_private_key(ec.SECP256R1())
    server_init = pb((1, UKEY_SERVER_INIT), (2, pb((1, 1), (2, os.urandom(32)), (3, P256_SHA512), (4, encode_public_key(priv)))))
    conn.write_raw(server_init)

    finish = await conn.read_raw()
    if not hmac.compare_digest(hashlib.sha512(finish).digest(), commitment):
        raise ProtocolError("commitment mismatch")
    fm = unpb(finish)
    if g(fm, 1) != UKEY_CLIENT_FINISH:
        raise ProtocolError("expected ClientFinish")
    peer_key = decode_public_key(g(unpb(g(fm, 2, b"")), 1, b""))
    pin, keys = derive_keys(priv, peer_key, client_init, server_init)

    await conn.read_raw()  # the client's plaintext ConnectionResponse
    conn.write_raw(connection_response())
    conn.set_keys(keys)
    conn.send_sharing(paired_key_encryption())
    await conn.next_sharing(SH_PAIRED_KEY_ENCRYPTION)
    conn.send_sharing(paired_key_result())
    await conn.next_sharing(SH_PAIRED_KEY_RESULT)
    return peer, pin


async def client_handshake(conn, endpoint_id, name):
    """Sender side, up to the encrypted channel. Returns the pin."""
    info = endpoint_info(name)
    conn.write_raw(offline(OFF_CONNECTION_REQUEST, 2, pb((1, endpoint_id), (2, name), (5, [5]), (6, info))))

    priv = ec.generate_private_key(ec.SECP256R1())
    finish = pb((1, UKEY_CLIENT_FINISH), (2, pb((1, encode_public_key(priv)))))
    commitment = pb((1, P256_SHA512), (2, hashlib.sha512(finish).digest()))
    client_init = pb((1, UKEY_CLIENT_INIT), (2, pb((1, 1), (2, os.urandom(32)), (3, commitment), (4, "AES_256_CBC-HMAC_SHA256"))))
    conn.write_raw(client_init)

    server_init = await conn.read_raw()
    sm = unpb(server_init)
    if g(sm, 1) != UKEY_SERVER_INIT:
        raise ProtocolError("expected ServerInit")
    si = unpb(g(sm, 2, b""))
    if g(si, 1) != 1 or g(si, 3) != P256_SHA512 or len(g(si, 2, b"")) != 32:
        raise ProtocolError("bad ServerInit")
    pin, keys = derive_keys(priv, decode_public_key(g(si, 4, b"")), client_init, server_init)

    conn.write_raw(finish)
    conn.write_raw(connection_response())
    resp = gm(gm(unpb(await conn.read_raw()), 2), 3)
    if g(resp, 3) != 1:
        raise ProtocolError("connection rejected")
    conn.set_keys(keys)
    conn.send_sharing(paired_key_encryption())
    await conn.next_sharing(SH_PAIRED_KEY_ENCRYPTION)
    conn.send_sharing(paired_key_result())
    await conn.next_sharing(SH_PAIRED_KEY_RESULT)
    return pin


# ---------------------------------------------------------------- files


def safe_name(name):
    name = os.path.basename(name.replace("\\", "/")).replace("\0", "").strip()
    return name if name not in ("", ".", "..") else "file"


def open_unique(directory, name):
    """Opens a new file without overwriting anything (O_EXCL)."""
    base, ext = os.path.splitext(name)
    for i in range(1000):
        path = os.path.join(directory, f"{base} ({i}){ext}" if i else name)
        try:
            return path, open(path, "xb")
        except FileExistsError:
            continue
    raise OSError("no free file name")


def downloads_dir():
    try:
        d = subprocess.run(["xdg-user-dir", "DOWNLOAD"], capture_output=True, text=True, timeout=3).stdout.strip()
    except Exception:
        d = ""
    return d if d and d != os.path.expanduser("~") else os.path.expanduser("~/Downloads")


def mime_type(path):
    import mimetypes
    return mimetypes.guess_type(path)[0] or "application/octet-stream"


def file_kind(mime, path):
    if path.lower().endswith(".apk"):
        return 3
    for prefix, kind in (("image/", 1), ("video/", 2), ("audio/", 4)):
        if mime.startswith(prefix):
            return kind
    return 0


# ---------------------------------------------------------------- daemon


class Daemon:
    def __init__(self):
        self.clients = {}  # writer -> {"scan": bool}
        self.devices = {}  # endpoint id -> device dict, while scanning
        # Every device seen, kept after scanning stops: the popout closes while files are picked.
        self.known = {}
        self.transfers = {}  # id -> transfer dict
        self.tasks = {}  # id -> asyncio task
        self.consent = {}  # id -> future
        self.endpoint_id = new_endpoint_id()
        self.retiring = []  # old publishers, withdrawn shortly after a re-announce
        self.name = socket.gethostname()
        self.visible = False
        self.search = True  # look for nearby devices at all
        self.downloads = None
        self.port = 0
        self.publisher = self.browser = self.ble = self.ble_adv = None
        self.bt_mac = bytes(6)  # set once the RFCOMM server is registered
        self.counter = 0
        self.idle_since = time.monotonic()

    # -- events

    def emit(self, ev):
        line = (json.dumps(ev) + "\n").encode()
        for w in list(self.clients):
            try:
                w.write(line)
            except Exception:
                self.clients.pop(w, None)

    def state(self):
        return {"event": "state", "visible": self.visible, "name": self.name,
                "search": self.search, "scanning": self.scanning(), "port": self.port}

    def scanning(self):
        return any(c["scan"] for c in self.clients.values())

    def update(self, t, **kw):
        t.update(kw)
        if "state" in kw:
            log(f"transfer {t['id']} {t['dir']} {t.get('peer')}: {t['state']}" + (f" ({t['error']})" if t.get("error") else ""))
        self.emit({"event": "transfer", **{k: v for k, v in t.items() if not k.startswith("_")}})

    def new_transfer(self, **kw):
        self.counter += 1
        t = {"id": str(self.counter), "progress": 0.0, "files": [], "text": None, "paths": [],
             "pin": None, "error": None, **kw}
        self.transfers[t["id"]] = t
        return t

    # -- advertising and discovery

    def apply_visibility(self):
        self.announce()
        self.emit(self.state())

    def announce(self):
        """(Re)publishes the service. A re-announce uses a new endpoint id, so it's a
        brand-new service rather than goodbye-then-hello under the same name (a phone
        that just started looking would drop us on the goodbye); the old one is
        withdrawn a few seconds later."""
        old, self.publisher = self.publisher, None
        stop_ble_nudge(self.ble_adv)
        self.ble_adv = None
        if self.visible and self.port:
            self.endpoint_id = new_endpoint_id()
            info = endpoint_info(self.name)
            self.publisher = subprocess.Popen(
                ["avahi-publish-service", service_name(self.endpoint_id), SERVICE_TYPE, str(self.port),
                 "n=" + b64e(info)],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            # Same endpoint id and info over BLE, so the phone ties both to one device.
            self.ble_adv = start_ble_advert("0xfef3", nearby_ble_advertisement(self.endpoint_id, info, self.bt_mac), "peripheral")
        if old:
            self.retiring.append(old)
            asyncio.get_running_loop().call_later(5 if self.publisher else 0, self._retire, old)

    def _retire(self, proc):
        if proc in self.retiring:
            self.retiring.remove(proc)
            stop_process(proc)

    async def apply_scan(self):
        """With search on, browsing runs the whole time (devices are listed as soon as
        the popout opens); the Bluetooth beacon that wakes Android only while a popout is open."""
        if self.search and not self.browser:
            self.browser = await asyncio.create_subprocess_exec(
                "avahi-browse", "-rpkl", SERVICE_TYPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            asyncio.ensure_future(self._browse(self.browser))
        elif not self.search and self.browser:
            self.browser.terminate()
            self.browser = None
            for dev_id in list(self.devices):
                self.emit({"event": "device_lost", "id": dev_id})
            self.devices.clear()
        beacon = self.search and self.scanning()
        if beacon and not self.ble:
            self.ble = start_ble_nudge()
            for dev in list(self.devices.values()):
                asyncio.ensure_future(self._probe(dev))
        elif not beacon and self.ble:
            stop_ble_nudge(self.ble)
            self.ble = None
        self.emit(self.state())

    def forget(self, device_id):
        self.known.pop(device_id, None)
        if self.devices.pop(device_id, None):
            self.emit({"event": "device_lost", "id": device_id})

    async def _probe(self, dev):
        """mDNS caches a phone for over an hour after it stops being visible
        (Android rarely says goodbye); a closed port means it's gone."""
        try:
            _, w = await asyncio.wait_for(asyncio.open_connection(dev["host"], dev["port"]), 3)
            w.close()
        except (OSError, asyncio.TimeoutError):
            self.forget(dev["id"])

    async def _browse(self, proc):
        async for raw in proc.stdout:
            if proc is not self.browser:  # search was turned off; ignore what it flushes on exit
                break
            dev = parse_browse_line(raw.decode(errors="replace"))
            if not dev or dev["id"] == self.endpoint_id:
                continue
            if dev.get("lost"):
                if self.devices.pop(dev["id"], None):
                    log(f"lost {dev['id']}")
                    self.emit({"event": "device_lost", "id": dev["id"]})
            elif dev.get("name"):
                # A phone gets a new id and port each time it turns visible; the old
                # entry lingers in the mDNS cache and isn't reachable any more.
                for old in [d for d in self.devices.values() if d["name"] == dev["name"] and d["id"] != dev["id"]]:
                    self.forget(old["id"])
                if dev["id"] not in self.devices:
                    log(f"found {dev['name']} at {dev['host']}:{dev['port']}")
                self.devices[dev["id"]] = self.known[dev["id"]] = dev
                self.emit({"event": "device", **dev})
        if proc is self.browser:
            log("avahi-browse exited; restarting")
            self.browser = None  # supervise() starts a new one

    async def supervise(self):
        """Restarts helpers that died: avahi-browse can exit, and a Bluetooth
        power cycle silently drops the advertisement and the beacon."""
        if self.search and not self.browser:
            await self.apply_scan()
        want_beacon = self.ble is not None
        if not (want_beacon or self.visible) or not shutil.which("bluetoothctl"):
            return
        try:
            proc = await asyncio.create_subprocess_exec(
                "bluetoothctl", "show", stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            show = (await asyncio.wait_for(proc.communicate(), 5))[0].decode(errors="replace")
        except (OSError, asyncio.TimeoutError):
            return
        if "Powered: yes" not in show:
            return
        if self.visible and "ActiveInstances: 0x00" in show:
            log("Bluetooth advertisement was dropped; re-announcing")
            self.announce()
        if want_beacon and "ActiveInstances: 0x00" in show:
            log("Bluetooth beacon was dropped; restarting it")
            stop_ble_nudge(self.ble)
            self.ble = start_ble_nudge()

    # -- inbound

    async def on_connection(self, reader, writer):
        if not self.visible or sum(1 for t in self.transfers.values() if t["dir"] == "in" and t["state"] in ("connecting", "asking", "receiving")) >= 3:
            writer.close()
            return
        conn = Connection(reader, writer, server=True)
        t = self.new_transfer(dir="in", peer="", state="connecting")
        self.tasks[t["id"]] = asyncio.current_task()
        try:
            await self.receive(conn, t)
        except asyncio.CancelledError:
            try:
                conn.send_sharing(sharing(SH_CANCEL))
            except Exception:
                pass
            self.update(t, state="cancelled")
        except PeerCancelled:
            self.update(t, state="cancelled", error="Cancelled by sender")
        except Exception as e:
            if t["state"] == "connecting":
                log(f"inbound handshake failed: {e!r}")
                self.transfers.pop(t["id"], None)  # never shown in the widget
            else:
                self.update(t, state="failed", error=str(e) or type(e).__name__)
        finally:
            for f in t.get("_open", {}).values():
                f["fh"].close()
            if t["state"] not in ("done", "rejected"):
                for p in t.get("_partial", []):
                    try:
                        os.unlink(p)
                    except OSError:
                        pass
                t["paths"] = []
            self.tasks.pop(t["id"], None)
            self.consent.pop(t["id"], None)
            await conn.disconnect()

    def on_rfcomm(self, sock):
        async def handle():
            reader, writer = await asyncio.open_connection(sock=sock)
            await self.on_connection(reader, writer)
        asyncio.ensure_future(handle())

    async def receive(self, conn, t):
        peer, pin = await asyncio.wait_for(server_handshake(conn), HANDSHAKE_TIMEOUT)
        intro = gm(await conn.next_sharing(SH_INTRODUCTION), 2)
        files = [unpb(f) for f in intro.get(1, [])]
        texts = [unpb(x) for x in intro.get(2, [])]
        t.update(peer=peer["name"], pin=pin)
        if not files and not texts:
            conn.send_sharing(sharing(SH_RESPONSE, 3, pb((1, UNSUPPORTED))))
            return self.update(t, state="failed", error="Unsupported content (only files, text and links)")

        t["files"] = [{"name": safe_name(g(f, 1, b"").decode(errors="replace")), "size": max(0, int64(g(f, 4, 0)))} for f in files]
        if texts:
            t["text"] = g(texts[0], 2, b"").decode(errors="replace") or "Text"
        total = sum(f["size"] for f in t["files"])
        dest = self.downloads or downloads_dir()

        fut = asyncio.get_running_loop().create_future()
        self.consent[t["id"]] = fut
        self.update(t, state="asking")
        notify = asyncio.ensure_future(self.ask_notification(t))
        try:
            accepted = await asyncio.wait_for(fut, CONSENT_TIMEOUT)
        except asyncio.TimeoutError:
            conn.send_sharing(sharing(SH_RESPONSE, 3, pb((1, TIMED_OUT))))
            return self.update(t, state="rejected", error="Timed out")
        finally:
            notify.cancel()
        if not accepted:
            conn.send_sharing(sharing(SH_RESPONSE, 3, pb((1, REJECT))))
            return self.update(t, state="rejected")
        os.makedirs(dest, exist_ok=True)
        if total and shutil.disk_usage(dest).free < total:
            conn.send_sharing(sharing(SH_RESPONSE, 3, pb((1, NOT_ENOUGH_SPACE))))
            return self.update(t, state="failed", error="Not enough disk space")

        pending = {}
        t["_partial"] = []
        for f, meta in zip(files, t["files"]):
            path, fh = open_unique(dest, meta["name"])
            t["_partial"].append(path)
            pending[int64(g(f, 3, 0))] = {"fh": fh, "size": meta["size"], "got": 0, "path": path}
        t["_open"] = dict(pending)
        for x in texts:
            conn.text_ids.add(int64(g(x, 4, 0)))
        done = asyncio.Event()
        received = [0]
        last = [0.0]

        def on_chunk(pid, header, chunk):
            if header is None:  # a text payload completed
                if conn.text_ids <= set(conn.texts) and not pending:
                    done.set()
                return
            f = pending.get(pid)
            if not f:
                raise ProtocolError("unknown file payload")
            if g(chunk, 2, 0) != f["got"]:
                raise ProtocolError("bad file offset")
            body = g(chunk, 3, b"")
            if f["got"] + len(body) > f["size"]:
                raise ProtocolError("file larger than announced")
            f["fh"].write(body)
            f["got"] += len(body)
            received[0] += len(body)
            if g(chunk, 1, 0) & 1:
                f["fh"].close()
                del pending[pid]
                del t["_open"][pid]
                if not pending and conn.text_ids <= set(conn.texts):
                    done.set()
            now = time.monotonic()
            if total and now - last[0] > 0.25:
                last[0] = now
                self.update(t, progress=received[0] / total)

        conn.on_file_chunk = on_chunk
        conn.send_sharing(sharing(SH_RESPONSE, 3, pb((1, ACCEPT))))
        self.update(t, state="receiving")
        if not pending and conn.text_ids <= set(conn.texts):
            done.set()
        # Errors from the reader arrive on the sharing queue, so wait on both.
        waiter = asyncio.ensure_future(done.wait())
        getter = asyncio.ensure_future(conn.sharing_frames.get())
        while not done.is_set():
            finished, _ = await asyncio.wait({waiter, getter}, return_when=asyncio.FIRST_COMPLETED)
            if getter in finished and not done.is_set():
                item = getter.result()
                if isinstance(item, Exception):
                    waiter.cancel()
                    raise item
                if g(gm(item, 2), 1) == SH_CANCEL:
                    waiter.cancel()
                    raise PeerCancelled()
                getter = asyncio.ensure_future(conn.sharing_frames.get())
        getter.cancel()

        text = next(iter(conn.texts.values()), b"").decode(errors="replace") if conn.texts else None
        if text is not None:
            copy_to_clipboard(text)
        self.update(t, state="done", progress=1.0, paths=t["_partial"], text=text if text is not None else t["text"])
        notify_done(t)

    async def ask_notification(self, t):
        what = t["text"] and "a link or text" or (t["files"][0]["name"] if len(t["files"]) == 1 else f"{len(t['files'])} files")
        proc = await asyncio.create_subprocess_exec(
            "dms", "notify", "-a", "Quick Share", "-i", "share", "-t", str(CONSENT_TIMEOUT * 1000),
            "-A", "accept=Accept", "-A", "decline=Decline",
            f"{t['peer']} wants to share {what}", f"PIN {t['pin']}",
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        try:
            out, _ = await proc.communicate()
            choice = out.decode().strip()
            if choice in ("accept", "decline"):
                self.answer(t["id"], choice == "accept")
        except asyncio.CancelledError:
            proc.kill()
            raise

    def answer(self, tid, accepted):
        fut = self.consent.get(tid)
        if fut and not fut.done():
            fut.set_result(accepted)

    # -- outbound

    async def send(self, device_id, paths, text=None):
        dev = self.known.get(device_id)
        t = self.new_transfer(dir="out", peer=dev["name"] if dev else device_id, state="connecting")
        self.tasks[t["id"]] = asyncio.current_task()
        conn = None
        try:
            if not dev:
                raise ProtocolError("device is no longer nearby")
            files = []
            for p in paths:
                if not os.path.isfile(p):
                    raise ProtocolError(f"not a file: {p}")
                files.append({"path": p, "name": safe_name(re.sub(r'[/\\?%*:|"<>=]', "_", os.path.basename(p))),
                              "size": os.path.getsize(p), "id": random.getrandbits(63)})
            t["files"] = [{"name": f["name"], "size": f["size"]} for f in files]
            t["text"] = text
            self.update(t)
            try:
                reader, writer = await asyncio.wait_for(asyncio.open_connection(dev["host"], dev["port"]), 10)
            except (OSError, asyncio.TimeoutError):
                self.forget(device_id)
                raise ProtocolError("device isn't reachable; make it visible and try again")
            conn = Connection(reader, writer, server=False)
            pin = await asyncio.wait_for(client_handshake(conn, self.endpoint_id, self.name), HANDSHAKE_TIMEOUT)

            if text is not None:
                tid = random.getrandbits(63)
                is_url = bool(re.match(r"^[a-z][a-z0-9+.-]*://\S+$", text, re.I))
                meta = pb((2, text[:40] if not is_url else re.sub(r"^\w+://([^/]+).*", r"\1", text)),
                          (3, TEXT_URL if is_url else 1), (4, tid), (5, len(text.encode())))
                intro = pb((2, meta))
            else:
                intro = pb((1, [pb((1, f["name"]), (2, file_kind(mime_type(f["path"]), f["path"])), (3, f["id"]),
                                   (4, f["size"]), (5, mime_type(f["path"]))) for f in files]))
            conn.send_sharing(sharing(SH_INTRODUCTION, 2, intro))
            self.update(t, pin=pin, state="waiting")
            resp = await conn.next_sharing(SH_RESPONSE, timeout=CONSENT_TIMEOUT + 30)
            status = g(gm(resp, 3), 1, 0)
            if status != ACCEPT:
                reason = {REJECT: None, NOT_ENOUGH_SPACE: "Not enough space on the device",
                          UNSUPPORTED: "Unsupported by the device", TIMED_OUT: "Timed out"}.get(status, "Declined")
                return self.update(t, state="rejected", error=reason)

            self.update(t, state="sending")
            if text is not None:
                conn.send_bytes_payload(text.encode(), tid)
            else:
                total = sum(f["size"] for f in files) or 1
                sent, last = 0, 0.0
                for f in files:
                    header = pb((1, f["id"]), (2, PAYLOAD_FILE), (3, f["size"]), (4, False), (5, f["name"]))
                    offset = 0
                    with open(f["path"], "rb") as fh:
                        while True:
                            body = fh.read(CHUNK)
                            if body:
                                conn.send(offline(OFF_PAYLOAD, 4, pb((1, 1), (2, header), (3, pb((1, 0), (2, offset), (3, body))))))
                                offset += len(body)
                                sent += len(body)
                                await conn.w.drain()
                                if conn.sharing_frames.qsize():
                                    await conn.next_sharing(timeout=1)  # raises on cancel or error
                                if time.monotonic() - last > 0.25:
                                    last = time.monotonic()
                                    self.update(t, progress=sent / total)
                            if not body or offset >= f["size"]:
                                break
                    conn.send(offline(OFF_PAYLOAD, 4, pb((1, 1), (2, header), (3, pb((1, 1), (2, offset))))))
            await conn.w.drain()
            # Let the receiver hang up once it has stored everything: Android drops
            # the transfer if the sender disconnects first (RQuickShare waits too).
            self.update(t, progress=1.0)
            try:
                await asyncio.wait_for(asyncio.shield(conn.reader_task), 120)
            except asyncio.TimeoutError:
                pass
            while not conn.sharing_frames.empty():
                item = conn.sharing_frames.get_nowait()
                if isinstance(item, dict) and g(gm(item, 2), 1) == SH_CANCEL:
                    raise PeerCancelled()
            self.update(t, state="done", progress=1.0)
        except asyncio.CancelledError:
            if conn and conn.keys:
                try:
                    conn.send_sharing(sharing(SH_CANCEL))
                except Exception:
                    pass
            self.update(t, state="cancelled")
        except PeerCancelled:
            self.update(t, state="cancelled", error="Cancelled by receiver")
        except Exception as e:
            self.update(t, state="failed", error=str(e) or type(e).__name__)
        finally:
            self.tasks.pop(t["id"], None)
            if conn:
                await conn.disconnect()

    # -- control socket

    async def on_client(self, reader, writer):
        self.clients[writer] = {"scan": False}
        writer.write((json.dumps(self.state()) + "\n").encode())
        for d in self.devices.values():
            writer.write((json.dumps({"event": "device", **d}) + "\n").encode())
        for t in self.transfers.values():
            writer.write((json.dumps({"event": "transfer", **{k: v for k, v in t.items() if not k.startswith("_")}}) + "\n").encode())
        try:
            async for line in reader:
                try:
                    await self.command(writer, json.loads(line))
                except Exception as e:
                    writer.write((json.dumps({"event": "error", "error": str(e)}) + "\n").encode())
        except ConnectionError:
            pass
        finally:
            self.clients.pop(writer, None)
            self.idle_since = time.monotonic()
            await self.apply_scan()
            writer.close()

    async def command(self, writer, c):
        cmd = c.get("cmd")
        if cmd == "config":
            changed = False
            if c.get("name") and c["name"] != self.name:
                self.name, changed = c["name"], True
            if "visible" in c and bool(c["visible"]) != self.visible:
                self.visible, changed = bool(c["visible"]), True
            if "downloads" in c:
                self.downloads = os.path.expanduser(c["downloads"]) if c["downloads"] else None
            if changed:
                self.apply_visibility()
            if "search" in c and bool(c["search"]) != self.search:
                self.search = bool(c["search"])
                await self.apply_scan()
        elif cmd == "scan":
            self.clients[writer]["scan"] = bool(c.get("on"))
            await self.apply_scan()
        elif cmd == "send":
            asyncio.ensure_future(self.send(c["device"], c.get("files") or [], c.get("text")))
        elif cmd in ("accept", "reject"):
            self.answer(c["id"], cmd == "accept")
        elif cmd == "cancel":
            task = self.tasks.get(c["id"])
            if task:
                task.cancel()
        elif cmd == "dismiss":
            for tid in [c["id"]] if c.get("id") else list(self.transfers):
                if self.transfers.get(tid, {}).get("state") in ("done", "failed", "rejected", "cancelled"):
                    self.transfers.pop(tid)
                    self.emit({"event": "transfer_removed", "id": tid})

    async def run(self):
        me = asyncio.current_task()
        for sig in (signal.SIGTERM, signal.SIGINT):  # so the finally below stops avahi and bluetoothctl
            asyncio.get_running_loop().add_signal_handler(sig, me.cancel)
        try:
            # IPv4 and IPv6: avahi publishes both addresses and Android may pick either.
            server = await asyncio.start_server(self.on_connection, None, PORT)
        except OSError:  # port taken: still works where no firewall is in the way
            server = await asyncio.start_server(self.on_connection, None, 0)
        self.port = server.sockets[0].getsockname()[1]
        if os.path.exists(SOCKET_PATH):
            os.unlink(SOCKET_PATH)
        await asyncio.start_unix_server(self.on_client, SOCKET_PATH)
        mac = start_rfcomm_server(asyncio.get_running_loop(), self.on_rfcomm)
        if mac:
            self.bt_mac = mac
        await self.apply_scan()
        try:
            while True:
                await asyncio.sleep(5)
                await self.supervise()
                if not self.clients and not self.tasks and time.monotonic() - self.idle_since > 30:
                    return
        finally:
            self.visible = False
            self.apply_visibility()
            for proc in list(self.retiring):
                self._retire(proc)
            self.search = False
            await self.apply_scan()


LOG_PATH = os.path.join(RUNTIME, "quickshare.log")


def log(msg):
    print(time.strftime("%H:%M:%S"), msg, file=sys.stderr, flush=True)


def new_endpoint_id():
    return "".join(random.choices(string.ascii_letters + string.digits, k=4))


def stop_process(proc):
    proc.terminate()
    try:
        proc.wait(2)
    except subprocess.TimeoutExpired:
        proc.kill()


def parse_browse_line(line):
    """One line of `avahi-browse -rpk` output; IPv4 only."""
    parts = line.rstrip("\n").split(";")
    if len(parts) < 4 or parts[0] not in ("=", "-") or parts[2] != "IPv4":
        return None
    eid = parse_service_name(parts[3])
    if not eid:
        return None
    if parts[0] == "-":
        return {"id": eid, "lost": True}
    if len(parts) < 10:
        return None
    m = re.search(r'"n=([A-Za-z0-9_-]+)"', parts[9])
    info = parse_endpoint_info(b64d(m.group(1))) if m else None
    if not info or not info["name"]:
        return None
    return {"id": eid, "name": info["name"], "type": info["type"], "host": parts[7], "port": int(parts[8])}


def start_ble_advert(uuid16, data, kind):
    """Registers one BLE advertisement (service data under uuid16) through a
    bluetoothctl kept running; stop it with stop_ble_nudge(). BlueZ sends it as an
    extended advertisement when it doesn't fit in 31 bytes."""
    if not shutil.which("bluetoothctl"):
        return None
    hexdata = " ".join(f"0x{b:02x}" for b in data)
    try:
        proc = subprocess.Popen(["bluetoothctl"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, text=True)
        proc.stdin.write(f"menu advertise\nservice {uuid16} {hexdata}\nback\nadvertise {kind}\n")
        proc.stdin.flush()
        return proc
    except OSError:
        return None


def start_ble_nudge():
    """Android only starts advertising over mDNS after it sees this BLE beacon.
    Service data only, as a broadcast, like RQuickShare: fits a legacy advertisement."""
    return start_ble_advert("0xfe2c", bytes.fromhex("fc128e0142000000000000000000") + os.urandom(10), "broadcast")


SERVICE_ID_HASH = hashlib.sha256(b"NearbySharing").digest()[:3]  # FC 9F 5E


def nearby_ble_advertisement(endpoint_id, info, bt_mac=bytes(6)):
    """What Google's own Quick Share receiver (Windows) advertises over BLE in
    Everyone mode, from google/nearby: a Nearby Connections advertisement (v1,
    P2P_POINT_TO_POINT) inside a BLE-medium advertisement (v2, socket v2, not fast).
    Phones find receivers this way; mDNS alone is unreliable."""
    inner = (bytes([0x23]) + SERVICE_ID_HASH + endpoint_id.encode() + bytes([len(info)]) + info
             + bt_mac        # a phone off Wi-Fi connects here over RFCOMM; zeros: Wi-Fi LAN only
             + b"\x00"      # UWB address length
             + b"\x00")     # extra field: not WebRTC-connectable
    device_token = hashlib.sha256(str(random.getrandbits(32)).encode()).digest()[:2]
    return bytes([(2 << 5) | (2 << 2)]) + SERVICE_ID_HASH + struct.pack(">I", len(inner)) + inner + device_token


# Nearby's RFCOMM service UUID for a service id: a name-based (v3) UUID of the id.
RFCOMM_UUID = str(uuid.UUID(bytes=hashlib.md5(b"NearbySharing").digest(), version=3))
RFCOMM_CHANNEL = 22  # any free one: the phone finds it through SDP
PROFILE_XML = """<node><interface name="org.bluez.Profile1">
<method name="Release"/>
<method name="RequestDisconnection"><arg type="o" direction="in"/></method>
<method name="NewConnection"><arg type="o" direction="in"/><arg type="h" direction="in"/><arg type="a{sv}" direction="in"/></method>
</interface></node>"""


def start_rfcomm_server(loop, on_socket):
    """Registers Nearby's RFCOMM service with BlueZ, as Google's Windows app does: a
    phone sharing drops off Wi-Fi and connects over Bluetooth to the address in our
    BLE advertisement. Each connection's socket goes to on_socket on the asyncio
    loop. Returns the adapter's address (6 bytes), or None without BlueZ/PyGObject."""
    try:
        from gi.repository import Gio, GLib
        bus = Gio.bus_get_sync(Gio.BusType.SYSTEM)
        objects = bus.call_sync("org.bluez", "/", "org.freedesktop.DBus.ObjectManager", "GetManagedObjects",
                                None, None, 0, -1, None).unpack()[0]
        addr = next(o["org.bluez.Adapter1"]["Address"] for o in objects.values() if "org.bluez.Adapter1" in o)

        def on_call(_conn, _sender, _path, _iface, method, params, inv):
            if method == "NewConnection":
                fd = inv.get_message().get_unix_fd_list().get(params.unpack()[1])
                log(f"Bluetooth connection from {params.unpack()[0]}")
                loop.call_soon_threadsafe(on_socket, socket.socket(fileno=fd))
            inv.return_value(None)

        bus.register_object("/quickshare/profile", Gio.DBusNodeInfo.new_for_xml(PROFILE_XML).interfaces[0],
                            on_call, None, None)
        # BlueZ only starts a server (and the SDP record phones look up) for an unknown UUID given a channel.
        opts = {"Name": GLib.Variant("s", "Quick Share"), "Role": GLib.Variant("s", "server"),
                "Channel": GLib.Variant("q", RFCOMM_CHANNEL),
                "RequireAuthentication": GLib.Variant("b", False),  # Nearby uses insecure RFCOMM: no pairing
                "RequireAuthorization": GLib.Variant("b", False)}
        bus.call_sync("org.bluez", "/org/bluez", "org.bluez.ProfileManager1", "RegisterProfile",
                      GLib.Variant("(osa{sv})", ("/quickshare/profile", RFCOMM_UUID, opts)), None, 0, -1, None)
    except Exception as e:
        log(f"no Bluetooth connections ({e}); phones must stay on Wi-Fi to send here")
        return None
    # The thread holds `bus`: GIO keeps the shared connection only while referenced,
    # and BlueZ drops the profile when it closes.
    threading.Thread(target=lambda: bus and GLib.MainLoop().run(), daemon=True).start()
    log(f"accepting Bluetooth connections on {addr}")
    return bytes.fromhex(addr.replace(":", ""))


def stop_ble_nudge(proc):
    if not proc:
        return
    try:
        proc.stdin.write("advertise off\nquit\n")
        proc.stdin.flush()
        proc.wait(2)
    except Exception:
        proc.kill()


def copy_to_clipboard(text):
    try:
        subprocess.Popen(["dms", "cl", "copy", "--", text], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        pass


def notify_done(t):
    if t["text"] is not None:
        args = [f"Received from {t['peer']}", "Copied to the clipboard"]
    else:
        args = [f"Received from {t['peer']}", ", ".join(os.path.basename(p) for p in t["paths"])]
        if len(t["paths"]) == 1:
            args += ["--file", t["paths"][0]]
    try:
        subprocess.Popen(["dms", "notify", "-a", "Quick Share", "-i", "share", *args],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        pass


def run_daemon():
    signal.signal(signal.SIGCHLD, signal.SIG_DFL)  # the client ignores it; we need real exit codes and waits
    os.makedirs(RUNTIME, exist_ok=True)
    lock = open(SOCKET_PATH + ".lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return  # another daemon is running
    asyncio.run(Daemon().run())


def run_client():
    """Relays stdin/stdout JSON lines to the daemon, starting it if needed."""
    signal.signal(signal.SIGCHLD, signal.SIG_IGN)  # reap the daemon we spawn when it exits
    sock = socket.socket(socket.AF_UNIX)
    for attempt in range(40):
        try:
            sock.connect(SOCKET_PATH)
            break
        except OSError:
            if attempt == 0:
                subprocess.Popen([sys.executable, os.path.abspath(__file__), "daemon"], start_new_session=True,
                                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=open(LOG_PATH, "w"))
            time.sleep(0.1)
    else:
        print(json.dumps({"event": "error", "error": "could not start the Quick Share service"}), flush=True)
        sys.exit(1)

    def pump_out():
        f = sock.makefile("rb")
        for line in f:
            sys.stdout.buffer.write(line)
            sys.stdout.buffer.flush()
        os._exit(0)

    threading.Thread(target=pump_out, daemon=True).start()
    for line in sys.stdin.buffer:
        sock.sendall(line)
    os._exit(0)


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode == "daemon":
        run_daemon()
    elif mode == "client":
        run_client()
    else:
        print(__doc__)
        sys.exit(2)
