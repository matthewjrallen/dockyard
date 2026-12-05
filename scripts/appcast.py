#!/usr/bin/env python3
import base64
import json
from datetime import datetime
from email.utils import format_datetime
from pathlib import Path
import re
import sys
from urllib.parse import urlsplit
import xml.etree.ElementTree as ET

namespace = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def semver(value):
    if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", value):
        raise ValueError(f"Invalid release version {value!r}")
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


def entries(path):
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
                or channel_name(item) not in ("stable", "beta")
                or not item.findtext("pubDate") or not item.findtext("description")):
            raise ValueError(f"Appcast contains an invalid entry for {marketing}")
        if any(version[0] == other[0] or version[1] == other[1] for other in entries):
            raise ValueError("Appcast contains a duplicate version or build")
        entries[version] = item
    return entries


def check_prior(prior, marketing, build):
    target = semver(marketing)
    if not re.fullmatch(r"[1-9][0-9]{0,14}", build):
        raise ValueError("Build must be a positive 1–15 digit integer")
    for old_marketing, old_build in entries(prior):
        if target <= old_marketing or int(build) <= old_build:
            raise ValueError("Version and build must both increase from the appcast")


def channel_name(item):
    channel = item.find(namespace + "channel")
    return "stable" if channel is None else channel.text or ""


def verify_generated(path, prior, marketing, build, archive, url, channel="stable"):
    previous = entries(prior) if prior else {}
    generated = entries(path)
    latest = (semver(marketing), int(build))
    if set(generated) != set(previous) | {latest}:
        raise ValueError("Appcast must retain all prior updates and add only the new version")
    for version, old_item in previous.items():
        retained = generated[version]
        if (retained.find("enclosure").attrib != old_item.find("enclosure").attrib
                or retained.findtext("description") != old_item.findtext("description")
                or retained.findtext("pubDate") != old_item.findtext("pubDate")
                or retained.findtext(namespace + "minimumSystemVersion") != old_item.findtext(namespace + "minimumSystemVersion")
                or channel_name(retained) != channel_name(old_item)):
            raise ValueError("Appcast changed a previous update's archive or notes")
    item = generated[latest]
    enclosure = item.find("enclosure")
    sign = enclosure.get(namespace + "edSignature")
    if (enclosure.get("url") != url or int(enclosure.get("length")) != Path(archive).stat().st_size
            or item.findtext(namespace + "minimumSystemVersion") != "15.0"
            or channel_name(item) != channel):
        raise ValueError("Appcast does not contain the expected URL, size, system version or channel")
    return sign


def key_for(path, version):
    marketing = semver(version)
    return next(((key, item) for key, item in entries(path).items() if key[0] == marketing), (None, None))


def signature(path, version):
    _, item = key_for(path, version)
    if item is None:
        raise ValueError(f"{version} is missing from the appcast")
    return item.find("enclosure").get(namespace + "edSignature")


def guard_releases(statuses_file, tag, prior):
    current = semver(tag[1:])
    known = {key[0] for key in entries(prior)}
    manual_releases = {"v1.2.1", "v1.3.0"}
    for line in Path(statuses_file).read_text().splitlines():
        release = json.loads(line)
        other = release["tag_name"]
        if other == tag or not other.startswith("v"):
            continue
        try:
            version = semver(other[1:])
        except ValueError:
            continue
        if version >= current:
            raise ValueError(f"Existing GitHub release {other} requires a higher version")
        if version not in known and not release["draft"] and other not in manual_releases:
            raise ValueError(f"Complete the Sparkle publication of {other} before releasing {tag}")


def verify_checksums(path, name):
    valid_names = {name + ".zip", name + ".dmg"}
    assets = set()
    for line in Path(path).read_text().splitlines():
        match = re.fullmatch(r"[0-9a-f]{64}  (.+)", line)
        if not match or match[1] not in valid_names or match[1] in assets:
            raise ValueError("Invalid release checksum file")
        assets.add(match[1])
    if assets != valid_names:
        raise ValueError("Missing DMG or ZIP checksum")


def reconcile(path, statuses_file, output, expected_tag="", expected_channel="", published_at=""):
    # GitHub's flag determines membership, including for a release promoted in the GitHub UI.
    statuses = {}
    for line in Path(statuses_file).read_text().splitlines():
        release = json.loads(line)
        if not release["draft"]:
            statuses[release["tag_name"]] = "beta" if release["prerelease"] else "stable"
    root = ET.parse(path, parser=ET.XMLParser(target=ET.TreeBuilder(insert_comments=True)))
    changed = False
    for key, item in zip(entries(path), root.findall("./channel/item")):
        tag = "v" + ".".join(map(str, key[0]))
        if tag not in statuses:
            raise ValueError(f"Retained update {tag} requires a published GitHub release")
        actual = statuses[tag]
        if tag == expected_tag and actual != expected_channel:
            raise ValueError(f"GitHub channel for {tag} changed to {actual}")
        if tag == expected_tag and published_at:
            stamp = datetime.fromisoformat(published_at.replace("Z", "+00:00"))
            item.find("pubDate").text = format_datetime(stamp)
            changed = True
        if channel_name(item) != actual:
            previous = item.find(namespace + "channel")
            if previous is not None:
                item.remove(previous)
            if actual == "beta":
                ET.SubElement(item, namespace + "channel").text = actual
            changed = True
    if changed:
        ET.register_namespace("sparkle", namespace[1:-1])
        root.write(output, encoding="utf-8", xml_declaration=True)
    else:
        Path(output).write_bytes(Path(path).read_bytes())
    return changed


def main():
    try:
        if sys.argv[1] == "prior":
            check_prior(*sys.argv[2:])
        elif sys.argv[1] == "verify":
            print(verify_generated(*sys.argv[2:]))
        elif sys.argv[1] == "signature":
            print(signature(*sys.argv[2:]))
        elif sys.argv[1] == "contains":
            sys.exit(0 if key_for(*sys.argv[2:])[1] is not None else 1)
        elif sys.argv[1] == "guard-releases":
            guard_releases(*sys.argv[2:])
        elif sys.argv[1] == "checksums":
            verify_checksums(*sys.argv[2:])
        elif sys.argv[1] == "reconcile":
            reconcile(*sys.argv[2:])
        else:
            raise ValueError("Unknown appcast operation")
    except (ET.ParseError, ValueError, OSError) as error:
        raise SystemExit(str(error))


if __name__ == "__main__":
    main()
