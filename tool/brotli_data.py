#!/usr/bin/env python3
"""Writes lib/format/brotli_data.g.dart from the sources of Brotli.

    pip download brotli==1.2.1 --no-binary :all: --no-deps
    tar xzf brotli-1.2.1.tar.gz
    python3 tool/brotli_data.py brotli-1.2.1

It holds what every decoder needs according to RFC 7932: the dictionary, the
contexts, and the transforms of the words with the text around them.
"""

import ast
import base64
import os
import re
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "lib", "format", "brotli_data.g.dart")
COMMON = os.path.join(sys.argv[1], "c", "common")


def source(name):
    text = open(os.path.join(COMMON, name), encoding="latin-1").read()
    return re.sub(r"/\*.*?\*/", "", text, flags=re.S)


def body(text, name):
    return re.search(re.escape(name) + r"[^=]*=\s*(\{.*?\}|.*?);", text, re.S)[1]


def strings(text):
    """Bytes of the string literals in a piece of C."""
    return b"".join(
        ast.literal_eval("b" + part) for part in re.findall(r'"(?:[^"\\]|\\.)*"', text)
    )


def numbers(text):
    return [int(n, 0) for n in re.findall(r"\b(?:0x[0-9a-fA-F]+|\d+)\b", text)]


words = body(source("dictionary_inc.h"), "kBrotliDictionaryData")
words = strings(words) if '"' in words else bytes(numbers(words))
contexts = bytes(numbers(body(source("context.c"), "_kBrotliContextLookupTable")))

transform = source("transform.c")
names = re.findall(r"(BROTLI_TRANSFORM_\w+)\s*=\s*(\d+)", source("transform.h"))
table = body(transform, "kTransformsData")
for name, value in sorted(names, key=lambda n: -len(n[0])):
    table = re.sub(name + r"\b", value, table)
transforms = bytes(numbers(table))
affixes = strings(body(transform, "kPrefixSuffix")) + b"\0"
starts = bytes(numbers(body(transform, "kPrefixSuffixMap")))

sizes = [len(words), len(contexts), len(transforms), len(affixes), len(starts)]
assert sizes == [122784, 2048, 363, 217, 50], sizes
packed = base64.b64encode(
    zlib.compress(words + contexts + transforms + affixes + starts, 9)
).decode()

with open(OUT, "w", encoding="utf-8") as out:
    out.write("// Written by tool/brotli_data.py from the sources of Brotli.\n//\n")
    for line in open(os.path.join(sys.argv[1], "LICENSE"), encoding="utf-8"):
        out.write(("// " + line).rstrip() + "\n")
    out.write(
        "\n"
        "/// Dictionary, contexts, transforms, affixes and where each affix starts,\n"
        "/// one after the other, as Base64 of zlib.\n"
        "const String brotliData =\n"
    )
    lines = [packed[i : i + 74] for i in range(0, len(packed), 74)]
    out.write("\n".join("    '%s'" % line for line in lines) + ";\n")
print(len(packed))
