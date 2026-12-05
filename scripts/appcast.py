#!/usr/bin/env python3
import base64
from pathlib import Path
import re
import sys
from urllib.parse import urlsplit
import xml.etree.ElementTree as ET

namespace = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def semver(value):
    if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", value):
        raise ValueError(f"Invalid stable version {value!r}")
    return tuple(int(part) for part in value.split("."))


def items(path):
    root = ET.parse(path).getroot()
    channel = root.find("channel")
    if root.tag != "rss" or channel is None:
        raise ValueError("Appcast must be an RSS channel")
    return channel.findall("item")


def version_info(item):
    enclosure = item.find("enclosure")
    if enclosure is None:
        raise ValueError("Appcast item has no enclosure")
    marketing = item.findtext(namespace + "shortVersionString") or enclosure.get(namespace + "shortVersionString", "")
    build = item.findtext(namespace + "version") or enclosure.get(namespace + "version", "")
    if not re.fullmatch(r"[1-9][0-9]{0,14}", build):
        raise ValueError(f"Invalid build number {build!r}")
    return semver(marketing), int(build)


def stable_entries(path):
    entries = {}
    for item in items(path):
        version = version_info(item)
        enclosure = item.find("enclosure")
        url = urlsplit(enclosure.get("url", ""))
        marketing = ".".join(map(str, version[0]))
        if (url.scheme != "https" or not url.hostname or url.username or url.query or url.fragment
                or not url.path.endswith(f"/v{marketing}/Dockyard-{marketing}.zip")
                or int(enclosure.get("length", 0)) <= 0
                or len(base64.b64decode(enclosure.get(namespace + "edSignature", ""), validate=True)) != 64
                or item.find(namespace + "channel") is not None
                or not item.findtext("pubDate") or not item.findtext("description")):
            raise ValueError(f"Appcast contains an invalid stable entry for {marketing}")
        if version in entries:
            raise ValueError("Appcast contains duplicate versions")
        entries[version] = item
    return entries


def check_prior(prior, marketing, build):
    target = semver(marketing)
    if not re.fullmatch(r"[1-9][0-9]{0,14}", build):
        raise ValueError("Build must be a positive 1–15 digit integer")
    for old_marketing, old_build in stable_entries(prior):
        if target <= old_marketing or int(build) <= old_build:
            raise ValueError("Version and build must both increase from the stable appcast")


def verify_generated(path, prior, marketing, build, archive, url):
    previous = stable_entries(prior) if prior else {}
    generated = stable_entries(path)
    latest = (semver(marketing), int(build))
    if set(generated) != set(previous) | {latest}:
        raise ValueError("Appcast must retain all prior updates and add only the new version")
    for version, old_item in previous.items():
        retained = generated[version]
        if (retained.find("enclosure").attrib != old_item.find("enclosure").attrib
                or retained.findtext("description") != old_item.findtext("description")):
            raise ValueError("Appcast changed a previous update's archive or notes")
    item = generated[latest]
    enclosure = item.find("enclosure")
    sign = enclosure.get(namespace + "edSignature")
    if (enclosure.get("url") != url or int(enclosure.get("length")) != Path(archive).stat().st_size
            or item.findtext(namespace + "minimumSystemVersion") != "15.0"):
        raise ValueError("Appcast does not contain the expected stable URL, size or system version")
    return sign


def main():
    try:
        if sys.argv[1] == "prior":
            check_prior(*sys.argv[2:])
        elif sys.argv[1] == "verify":
            print(verify_generated(*sys.argv[2:]))
        else:
            raise ValueError("Unknown appcast operation")
    except (ET.ParseError, ValueError, OSError) as error:
        raise SystemExit(str(error))


if __name__ == "__main__":
    main()
