"""Packs the Atom Material icons into Sources/CFileIcons/icons.bin.

    python3 -I Resources/pack-file-icons.py <checkout of AtomMaterialUI/iconGenerator>

The file begins with the length of an index, which is JSON packed with zlib; each icon follows, an SVG packed the same way.
A rule of the pack is a regular expression with a priority. Nearly all of them stand for a few names or endings, which are
listed here, so that finding an icon takes some look-ups instead of 2,000 expressions.
"""
import json
import os
import re
import struct
import sys
import zlib

try:
    from re import _parser as parser
except ImportError:
    import sre_parse as parser

# A few drawings are larger than 100 KB, which is not worth it for a file type that hardly anyone has.
LARGEST = 20_000
MOST_NAMES = 2_000
# They take `cart.service.ts` for Angular or Nest in every project; the plugin has switches for them.
FRAMEWORKS = re.compile(r"angular(2|app|comp|contr|dir|guard|inter|mod|pipe|res|rout|serv)|nest(?!$|config|land)|ngrx|rails|recoil")


def expand(parts):
    """All texts that a part of an expression stands for; None when there is no end to them."""
    texts = [""]
    for op, value in parts:
        op = str(op)
        if op == "LITERAL":
            found = [chr(value)]
        elif op == "IN":
            found = []
            for kind, item in value:
                if str(kind) == "LITERAL":
                    found.append(chr(item))
                elif str(kind) == "RANGE" and item[1] - item[0] < 12:
                    found += [chr(code) for code in range(item[0], item[1] + 1)]
                else:
                    return None
        elif op == "BRANCH":
            found = []
            for branch in value[1]:
                inner = expand(branch)
                if inner is None:
                    return None
                found += inner
        elif op == "SUBPATTERN":
            found = expand(value[-1])
        elif op == "MAX_REPEAT" and value[1] == 1:
            found = expand(value[2])
            if found is not None and value[0] == 0:
                found = [""] + found
        elif op == "ANY":
            # Meant as a dot: `package.json`.
            found = ["."]
        else:
            return None
        if found is None or len(texts) * len(found) > MOST_NAMES:
            return None
        texts = [text + item for text in texts for item in found]
    return list(dict.fromkeys(texts))


def names(pattern):
    """(whole names, endings), or None. The plugin wants the whole name to match, so what does not begin with `.*` is a name."""
    body = re.sub(r"^\^?(\.\*)?|\$$", "", pattern)
    if "/" in body:
        return None
    texts = expand(parser.parse(body))
    if texts is None or "" in texts:
        return None
    return ([], texts) if re.match(r"\^?\.\*", pattern) else (texts, [])


def packed(path):
    text = open(path, encoding="utf-8").read()
    text = re.sub(r"<!--.*?-->|<\?xml.*?\?>|<!DOCTYPE.*?>", "", text, flags=re.S)
    text = re.sub(r'\s+data-[\w-]+="[^"]*"', "", text)
    text = re.sub(r"\s+", " ", re.sub(r">\s+<", "><", text)).strip()
    return text.encode() if len(text) <= LARGEST else None


def main(source):
    icons, blob, numbers = [], b"", {}

    def icon(folder, name):
        nonlocal blob
        key = folder + "/" + name
        if key not in numbers:
            path = os.path.join(source, "assets/icons", key + ".svg")
            svg = packed(path) if os.path.exists(path) else None
            if svg is None:
                numbers[key] = None
            else:
                data = zlib.compress(svg, 9)[2:-4]
                numbers[key] = len(icons)
                icons.append([len(blob), len(data), len(svg)])
                blob += data
        return numbers[key]

    def rules(file):
        found = [rule["value"] for rule in json.load(open(os.path.join(source, file)))["associations"]["associations"]["regex"]]
        return [(int(rule["priority"]), rule["pattern"], rule["icon"].rsplit("/", 1)[-1][:-4]) for rule in found]

    def table(file, number):
        whole, ending, expressions = {}, {}, []
        for priority, pattern, name in rules(file):
            value = None if FRAMEWORKS.match(name) else number(name)
            if value is None:
                continue
            found = names(pattern)
            if found is None:
                expressions.append([pattern, priority, value])
                continue
            for target, texts in zip((whole, ending), found):
                for text in texts:
                    if text not in target or target[text][0] < priority:
                        target[text] = [priority, value]
        return {"names": whole, "endings": ending, "expressions": expressions}

    def folder(name):
        closed, opened = icon("folders", name), icon("foldersOpen", name)
        if closed is None:
            return None
        # The open one is always the number after the closed one.
        assert opened in (None, closed + 1)
        if opened is None:
            icons.append(icons[closed])
        return closed

    files = table("icon_associations.json", lambda name: icon("files", name))
    for name, endings in {"image": "png jpg jpeg gif webp ico bmp tif tiff icns heic", "svg": "svg", "audio": "mp3 wav m4a ogg flac", "video": "mp4 mov webm avi mkv"}.items():
        for ending in endings.split():
            if icon("files", name) is not None:
                files["endings"].setdefault("." + ending, [10, icon("files", name)])
    dark = {number: icon("files", key[6:] + "_dark") for key, number in list(numbers.items()) if key.startswith("files/") and number is not None}
    dark = {number: other for number, other in dark.items() if other is not None}
    index = {"dark": dark, "icons": icons, "files": files, "folders": table("folder_associations.json", folder),
             "file": icon("files", "text"), "folder": folder("folder")}
    data = zlib.compress(json.dumps(index, separators=(",", ":"), ensure_ascii=False).encode(), 9)[2:-4]
    raw = len(json.dumps(index, separators=(",", ":"), ensure_ascii=False).encode())
    target = os.path.join(os.path.dirname(__file__), "../Sources/CFileIcons/icons.bin")
    with open(target, "wb") as out:
        out.write(struct.pack("<II", len(data), raw) + data + blob)
    print(f"{len(icons)} icons, {os.path.getsize(target)} bytes; index {raw}")
    for name in ("files", "folders"):
        print(name, {key: len(value) for key, value in index[name].items()}, [e[0] for e in index[name]["expressions"]])


main(sys.argv[1])
