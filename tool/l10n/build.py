#!/usr/bin/env python3
"""Builds assets/l10n/ from Penpot's translations and from the texts of our own.

    git clone --depth 1 --branch 2.20.0 https://github.com/penpot/penpot
    pip install babel
    python3 tool/l10n/build.py penpot/frontend/translations

`texts.json` lists every English text from the code. If Penpot has translated it
already, a template names Penpot's text, otherwise it is `null`:

    @{labels.delete}     the text with this key
    @{labels.pages#1}    plural
    @{labels.name~}      without "(%s)" at the end, that is a keyboard shortcut
    @{labels.name^}      with a capital first letter
    @{labels.name|a|b}   a and b instead of the first two %s

If a word has several meanings, `#` and the first argument of `trIn` follow it
in our own files.

If a key is missing in a language, the text stays English there, as in Penpot.
Texts that Penpot does not know can be added in `own/<language>.json` (English
text -> translation), German is complete there. Dates come from the CLDR.
"""

import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "..", "assets", "l10n")

# Language as in Penpot -> file there, code in the CLDR.
LANGUAGES = {
    "de": ("de", "de"), "es": ("es", "es"), "ca": ("ca", "ca"),
    "nl": ("nl", "nl"), "eu": ("eu", "eu"), "fr": ("fr", "fr"),
    "fr_ca": ("fr_CA", "fr_CA"), "gl": ("gl", "gl"), "ha": ("ha", "ha"),
    "hr": ("hr", "hr"), "ig": ("ig", "ig"), "it": ("it", "it"),
    "ms": ("ms", "ms"), "nb_no": ("nb_NO", "nb"), "pl": ("pl", "pl"),
    "pt_br": ("pt_BR", "pt_BR"), "pt_pt": ("pt_PT", "pt_PT"),
    "id": ("id", "id"), "ro": ("ro", "ro"), "sv": ("sv", "sv"),
    "tr": ("tr", "tr"), "el": ("el", "el"), "ru": ("ru", "ru"),
    "uk": ("ukr_UA", "uk"), "cs": ("cs", "cs"), "lv": ("lv", "lv"),
    "sr": ("sr", "sr"), "fo": ("fo", "fo"), "yo": ("yo", "yo"),
    "ko": ("ko", "ko"), "he": ("he", "he"), "hi": ("hi", "hi"),
    "ar": ("ar", "ar"), "fa": ("fa", "fa"), "ja": ("jpn_JP", "ja"),
    "zh_cn": ("zh_CN", "zh_CN"), "zh_hant": ("zh_Hant", "zh_Hant"),
}

# Where the first form is not the singular: the forms for one and for several.
FORMS = {"ar": (1, 3), "lv": (1, 2)}

KEY = re.compile(r"@\{([\w.\-]+)(?:#(\d))?([~^]*)((?:\|(?:[^{}|]|\{\d\})*)*)\}")


def read_po(path):
    """Key -> forms (singular, plural)."""
    found, key, forms, field = {}, None, {}, None
    for line in open(path, encoding="utf-8"):
        line = line.rstrip("\n").replace("\t", "\\t")
        start = re.match(r'(msgid|msgid_plural|msgstr|msgstr\[(\d)\]) (".*")$', line)
        if start:
            name, form, text = start[1], start[2], json.loads(start[3])
            if name == "msgid":
                if key:
                    found[key] = forms
                key, forms, field = text, {}, "key"
            elif name == "msgid_plural":
                field = None
            else:
                field = int(form or 0)
                forms[field] = text
        elif line.startswith('"') and field is not None:
            if field == "key":
                key += json.loads(line)
            else:
                forms[field] += json.loads(line)
        elif not line.startswith("#"):
            field = None
    if key:
        found[key] = forms
    return found


def with_values(text, values):
    """Replaces every %s, without `values` by {0}, {1} …"""
    count = iter(range(10))

    def replace(match):
        if match[0] == "%%":
            return "%"
        index = next(count)
        if not values:
            return "{%d}" % index
        return values[index] if index < len(values) else ""

    return re.sub(r"%s|%%", replace, text)


def like(source, text):
    """White space and punctuation at the edges as in the English text."""
    text, end = text.strip(), source.rstrip()
    if not end.endswith(":"):
        text = re.sub(r"\s*[:：]$", "", text)
    if not end.endswith(("…", "...")):
        text = re.sub(r"\s*(…|\.\.\.)$", "", text)
    if not end.endswith(".") and len(text) < 60 and text.count(".") == 1:
        text = re.sub(r"\.$", "", text)
    before = source[: len(source) - len(source.lstrip())]
    return before + text + source[len(end):]


def fill(source, template, texts, english):
    """The template in one language, None if something is missing there."""
    is_whole = True
    slots = set(re.findall(r"\{\d\}", source))

    def replace(match):
        nonlocal is_whole
        key, form, flags, values = match.groups()
        forms = texts.get(key, {})
        text = forms.get(int(form or 0)) or forms.get(0)
        original = english[key].get(int(form or 0)) or english[key][0]
        # Some translations have a broken %s, then rather the English one.
        is_broken = text and (
            text.count("%s") < original.count("%s")
            or text.replace("%s", "").count("%") > original.replace("%s", "").count("%")
        )
        if not text or is_broken:
            is_whole = False
            return ""
        text = re.sub(r"</?[a-zA-Z][^>]*>", "", text)
        text = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", text)
        if "~" in flags:
            text = re.sub(r"\s*([(（]\s*%s\s*[)）]|%s)", "", text)
        text = with_values(text, values.split("|")[1:])
        return text[:1].upper() + text[1:] if "^" in flags else text

    text = KEY.sub(replace, template)
    extra = set(re.findall(r"\{\d\}", text)) - slots
    if extra and re.search(r"^(An?|One) |\b1\b", source):
        # “1 page” is “{0} page” in languages without a plural.
        text = re.sub(r"\{\d\}", "1", text)
    elif extra:
        return None
    # Some have nothing but the number.
    if re.search("[a-z]{3}", source) and not re.search(r"[^\W\d_]", re.sub(r"\{\d\}", "", text)):
        return None
    return like(source, text) if is_whole else None


def dates(code):
    from babel import Locale

    locale = Locale.parse(code)
    fields = locale._data["date_fields"]

    def pattern(name, slots):
        parts = re.findall(r"'([^']*)'|(d+|M+|y+)|(.)", locale.date_formats[name].pattern)
        return "".join(slots[token[0]](token) if token else quoted + other
                       for quoted, token, other in parts)

    def forms(unit, direction):
        texts = fields.get(unit, {}).get(direction)
        if not texts:
            return None
        names = sorted(texts)
        which = "".join(str(names.index(n if (n := locale.plural_form(i)) in texts else "other"))
                        for i in range(1, 60))
        return [which] + [texts[name] for name in names]

    units = ("minute", "hour", "day", "month", "year")
    past = {unit: forms(unit, "past") for unit in units}
    future = {unit: forms(unit, "future") for unit in ("hour", "day")}
    months = locale.months["format"]["wide"]
    return {
        "day": pattern("long", {"d": lambda _: "{0}", "M": lambda t: "{1}", "y": lambda _: "{2}"}),
        "short": pattern("short", {
            "d": lambda t: "{3}" if len(t) > 1 else "{0}",
            "M": lambda t: "{4}" if len(t) > 1 else "{1}",
            "y": lambda _: "{2}",
        }),
        "months": [months[i] if "M" * 3 in locale.date_formats["long"].pattern else str(i)
                   for i in range(1, 13)],
        "ago": past if all(past.values()) else None,
        "in": future if all(future.values()) else None,
    }


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    texts = json.load(open(os.path.join(HERE, "texts.json"), encoding="utf-8"))
    os.makedirs(OUT, exist_ok=True)
    english_dates = dates("en")
    english = read_po(os.path.join(sys.argv[1], "en.po"))
    for code, (file, cldr) in LANGUAGES.items():
        penpot = read_po(os.path.join(sys.argv[1], file + ".po"))
        if code in FORMS:
            one, many = FORMS[code]
            penpot = {
                key: {0: forms.get(one), 1: forms.get(many)} if len(forms) > 2 else forms
                for key, forms in penpot.items()
            }
        result = {}
        for source, template in texts.items():
            if template and (text := fill(source.split("#")[0], template, penpot, english)):
                result[source] = text
        own = os.path.join(HERE, "own", code + ".json")
        if os.path.exists(own):
            result.update(json.load(open(own, encoding="utf-8")))
        when = {key: value or english_dates[key] for key, value in dates(cldr).items()}
        with open(os.path.join(OUT, code + ".json"), "w", encoding="utf-8") as out:
            json.dump({"dates": when, "texts": result}, out, ensure_ascii=False, indent=1)
            out.write("\n")
        print(f"{code:8} {len(result):5} of {len(texts)}")


if __name__ == "__main__":
    main()
