#!/usr/bin/env python3
import base64
from pathlib import Path
import re
import sys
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


def check_prior(prior, marketing, build):
    target = semver(marketing)
    if not re.fullmatch(r"[1-9][0-9]{0,14}", build):
        raise ValueError("Build must be a positive 1–15 digit integer")
    for item in items(prior):
        old_marketing, old_build = version_info(item)
        if target <= old_marketing or int(build) <= old_build:
            raise ValueError("Version and build must both increase from the stable appcast")


def verify_generated(path, prior, marketing, build, archive, url):
    previous = {version_info(item) for item in items(prior)} if prior else set()
    generated = items(path)
    versions = {version_info(item) for item in generated}
    latest = (semver(marketing), int(build))
    if not previous.issubset(versions) or latest not in versions:
        raise ValueError("Appcast must retain all prior updates and include the newly generated version")
    if len(versions) != len(generated):
        raise ValueError("Appcast contains duplicate versions")
    item = next(item for item in generated if version_info(item) == latest)
    enclosure = item.find("enclosure")
    sign = enclosure.get(namespace + "edSignature", "")
    if (enclosure.get("url") != url or int(enclosure.get("length", 0)) != Path(archive).stat().st_size
            or len(base64.b64decode(sign, validate=True)) != 64
            or not item.findtext("pubDate") or not item.findtext("description")
            or item.findtext(namespace + "minimumSystemVersion") != "15.0"
            or item.findtext(namespace + "channel")):
        raise ValueError("Appcast does not contain the expected stable URL, signature, metadata, or release notes")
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
