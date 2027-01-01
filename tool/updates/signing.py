"""The key that signs every release, see key.sh. It never leaves the keychain of
the Mac, Sparkle's tools sign with it there. Tests bring a file with a key of
their own, without a Mac that needs the Python package cryptography.
"""

import base64
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))


class Key:
    def __init__(self, path=None):
        self.path = path
        self.by_hand = path is not None and sys.platform != "darwin"
        if self.by_hand:
            from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

            with open(path) as file:
                self.secret = Ed25519PrivateKey.from_private_bytes(base64.b64decode(file.read()))

    def _sparkle(self, program, *options):
        command = ["bash", os.path.join(HERE, "sparkle.sh"), program, *options]
        return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout.strip()

    @property
    def _source(self):
        return ["--ed-key-file", self.path] if self.path else ["--account", "punktir"]

    @property
    def public(self):
        """32 bytes, everybody may know them."""
        if self.by_hand:
            from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

            return self.secret.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        assert self.path is None, "Only the keychain and cryptography know the public part"
        return base64.b64decode(self._sparkle("generate_keys", "--account", "punktir", "-p"))

    def sign(self, data):
        """64 bytes."""
        if self.by_hand:
            return self.secret.sign(data)
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "data")
            with open(path, "wb") as file:
                file.write(data)
            return base64.b64decode(self.sign_file(path))

    def sign_file(self, path):
        """As the list of the release has it."""
        if self.by_hand:
            with open(path, "rb") as file:
                return base64.b64encode(self.sign(file.read())).decode()
        return self._sparkle("sign_update", *self._source, "-p", path)

    def sign_list(self, path):
        """Writes the signature into the list itself."""
        if not self.by_hand:
            self._sparkle("sign_update", *self._source, path)
            return
        signature, length = self.sign_file(path), os.path.getsize(path)
        with open(path, "a", encoding="utf-8", newline="\n") as file:
            # As sign_update does it.
            file.write(f"<!-- sparkle-signatures:\nedSignature: {signature}\nlength: {length}\n-->\n")
