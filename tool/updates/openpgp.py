"""Signatures for the package managers of Linux, which only know OpenPGP.

There, a signature with Ed25519 is the signature of a hash. So the key that
signs every release works for that too, and nobody needs a second one or GnuPG.
See RFC 9580, this writes the older version 4 that every system can read.
"""

import base64
import hashlib
import struct
import time

# When the key was made, as far as OpenPGP is concerned. It is part of its
# fingerprint, so it must never change.
CREATED = 1767225600
NAME = b"Punktir (updates) <1187276+girafic@users.noreply.github.com>"

ED25519 = bytes.fromhex("2b06010401da470f01")
SHA512 = 10


def _number(data):
    value = int.from_bytes(data, "big")
    return struct.pack(">H", value.bit_length()) + value.to_bytes((value.bit_length() + 7) // 8, "big")


def _packet(kind, body):
    size = len(body)
    if size < 192:
        length = bytes([size])
    elif size < 8384:
        length = bytes([((size - 192) >> 8) + 192, (size - 192) & 255])
    else:
        length = b"\xff" + struct.pack(">I", size)
    return bytes([0xC0 | kind]) + length + body


def _field(kind, data):
    return bytes([len(data) + 1, kind]) + data


class Signer:
    """`sign` gets bytes and returns their signature with Ed25519."""

    def __init__(self, public, sign):
        self.sign = sign
        self.key = struct.pack(">BIB", 4, CREATED, 22) + bytes([len(ED25519)]) + ED25519 + _number(b"\x40" + public)
        self.fingerprint = hashlib.sha1(self._hashed_key()).digest()

    def _hashed_key(self):
        return b"\x99" + struct.pack(">H", len(self.key)) + self.key

    def _signature(self, kind, data, created, fields=b""):
        hashed = _field(33, b"\x04" + self.fingerprint) + _field(2, struct.pack(">I", created)) + fields
        head = bytes([4, kind, 22, SHA512]) + struct.pack(">H", len(hashed)) + hashed
        digest = hashlib.sha512(data + head + b"\x04\xff" + struct.pack(">I", len(head))).digest()
        signature = self.sign(digest)
        assert len(signature) == 64
        issuer = _field(16, self.fingerprint[-8:])
        return _packet(2, head + struct.pack(">H", len(issuer)) + issuer + digest[:2]
                       + _number(signature[:32]) + _number(signature[32:]))

    def certificate(self):
        """The public key, as the package managers want it."""
        # It may certify and sign, and prefers modern hashes.
        fields = _field(27, b"\x03") + _field(21, bytes([SHA512, 8])) + _field(30, b"\x01")
        name = b"\xb4" + struct.pack(">I", len(NAME)) + NAME
        return armor("PUBLIC KEY BLOCK", _packet(6, self.key) + _packet(13, NAME)
                     + self._signature(0x13, self._hashed_key() + name, CREATED, fields))

    def detached(self, data):
        return armor("SIGNATURE", self._signature(0, data, int(time.time())))

    def clear(self, text):
        """The text with its signature in the same file."""
        lines = [line.rstrip(" \t\r") for line in text.rstrip("\n").split("\n")]
        signature = self._signature(1, "\r\n".join(lines).encode(), int(time.time()))
        escaped = "\n".join("- " + line if line.startswith("-") else line for line in lines)
        return ("-----BEGIN PGP SIGNED MESSAGE-----\nHash: SHA512\n\n"
                + escaped + "\n" + armor("SIGNATURE", signature))


def armor(title, data):
    crc = 0xB704CE
    for byte in data:
        crc ^= byte << 16
        for _ in range(8):
            crc <<= 1
            if crc & 0x1000000:
                crc ^= 0x1864CFB
    text = base64.b64encode(data).decode()
    lines = [text[i:i + 64] for i in range(0, len(text), 64)]
    check = base64.b64encode(crc.to_bytes(3, "big")).decode()
    return "\n".join([f"-----BEGIN PGP {title}-----", "", *lines, f"={check}", f"-----END PGP {title}-----", ""])


def unarmor(text):
    """The packets without the letters around them, as gpgv wants a key."""
    lines = text.split("\n\n", 1)[1].split("\n=", 1)[0]
    return base64.b64decode(lines)
