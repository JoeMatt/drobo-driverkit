"""Generate one release item for the stable DroboDriverKit update channel."""
import base64
import os
from pathlib import Path
import re
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)

version = os.environ["VERSION"]
build = os.environ["BUILD_NUMBER"]
signature = os.environ["UPDATE_SIGNATURE"]
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or not build.isdecimal():
    raise SystemExit("Invalid release version or build number")
if len(base64.b64decode(signature, validate=True)) != 64:
    raise SystemExit("Invalid update signature")
path = Path("build/release") / f"DroboDriverKit-{version}-arm64.zip"
url = f"https://github.com/JoeMatt/drobo-driverkit/releases/download/v{version}/{path.name}"

rss = ET.Element("rss", version="2.0")
channel = ET.SubElement(rss, "channel")
ET.SubElement(channel, "title").text = "DroboDriverKit updates"
item = ET.SubElement(channel, "item")
ET.SubElement(item, "title").text = f"DroboDriverKit {version}"
ET.SubElement(item, f"{{{SPARKLE}}}version").text = build
ET.SubElement(item, f"{{{SPARKLE}}}shortVersionString").text = version
ET.SubElement(item, f"{{{SPARKLE}}}hardwareRequirements").text = "arm64"
ET.SubElement(item, f"{{{SPARKLE}}}minimumSystemVersion").text = "14.0"
ET.SubElement(item, "enclosure", {
    "url": url,
    "length": str(path.stat().st_size),
    "type": "application/octet-stream",
    f"{{{SPARKLE}}}edSignature": signature,
})
ET.indent(rss)
ET.ElementTree(rss).write(path.with_name("appcast.xml"), encoding="utf-8", xml_declaration=True)
