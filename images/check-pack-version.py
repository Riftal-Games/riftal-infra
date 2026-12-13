#!/usr/bin/env python3
"""Fails when a resource pack's contents changed and its version did not go up.

Usage: check-pack-version.py <pack at the base> <pack now>

Compares the two .mcpack files member by member. manifest.json is compared
without its version fields, since those are what this check is about. When
anything else differs, the header version must be strictly higher than the
base's and every module version must equal the header's, so a client that has
cached the old pack fetches the new one.
"""
import json
import sys
import zipfile


def members(path):
    with zipfile.ZipFile(path) as z:
        return {i.filename: z.read(i.filename) for i in z.infolist() if not i.is_dir()}


def manifest(raw):
    doc = json.loads(raw)
    header, modules = tuple(doc["header"]["version"]), [tuple(m["version"]) for m in doc["modules"]]
    del doc["header"]["version"]
    for m in doc["modules"]:
        del m["version"]
    return doc, header, modules


def dotted(version):
    return ".".join(str(part) for part in version)


def check(base_path, now_path):
    """The reason the pack fails, or None."""
    base, now = members(base_path), members(now_path)
    changed = sorted(n for n in set(base) | set(now) if n != "manifest.json" and base.get(n) != now.get(n))
    base_doc, base_header, _ = manifest(base["manifest.json"])
    now_doc, now_header, now_modules = manifest(now["manifest.json"])
    if base_doc != now_doc:
        changed.append("manifest.json")
    if not changed:
        return None
    shown = ", ".join(changed[:3]) + (" and %d more" % (len(changed) - 3) if len(changed) > 3 else "")
    if now_header <= base_header:
        return "contents changed (%s) and the header version is %s, not above %s" % (
            shown, dotted(now_header), dotted(base_header))
    odd = [dotted(m) for m in now_modules if m != now_header]
    if odd:
        return "contents changed (%s), header version %s, and a module is at %s" % (
            shown, dotted(now_header), ", ".join(odd))
    return None


def main(argv):
    if len(argv) != 3:
        sys.stderr.write("usage: check-pack-version.py <pack at the base> <pack now>\n")
        return 2
    try:
        reason = check(argv[1], argv[2])
    except (OSError, KeyError, ValueError, zipfile.BadZipFile) as err:
        sys.stderr.write("cannot compare the packs: %s\n" % err)
        return 1
    if reason:
        sys.stderr.write(reason + "\n")
        return 1
    print("ok")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
