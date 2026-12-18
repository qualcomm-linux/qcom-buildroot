#!/usr/bin/env python3
"""monaco/lava/rawprogram.py: a rawprogram0.xml for some partitions of a layout.

Usage: rawprogram.py <layout> <output> <label>:<file> ...

<layout> is the rawprogram0.xml of a complete eMMC image of the board, such
as the Yocto one: it gives the start sector and the size of each partition.
For each <label>:<file>, the output gets the <program> entry of <label> from
the layout, with <file> as its filename. The files are in the directory of
<output>. The script fails if the layout has no <label>, or if a file does
not fit in its partition.
"""
import os
import sys
import xml.etree.ElementTree as ET


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__.split("\n\n")[1])
    layout, out, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
    programs = {}
    for e in ET.parse(layout).getroot().iter("program"):
        programs.setdefault(e.get("label"), e)

    data = ET.Element("data")
    for pair in pairs:
        label, _, name = pair.partition(":")
        src = programs.get(label)
        if src is None:
            sys.exit(f"ERROR: no partition {label} in {layout}")
        size = os.path.getsize(os.path.join(os.path.dirname(out), name))
        room = int(src.get("num_partition_sectors")) * int(src.get("SECTOR_SIZE_IN_BYTES"))
        if size > room:
            sys.exit(f"ERROR: {name} ({size} bytes) does not fit in {label} ({room} bytes)")
        e = ET.SubElement(data, "program", dict(src.attrib))
        e.set("filename", name)
        e.set("file_sector_offset", "0")
        e.set("sparse", "false")

    ET.indent(data)
    with open(out, "wb") as f:
        ET.ElementTree(data).write(f, encoding="utf-8", xml_declaration=True)
        f.write(b"\n")


if __name__ == "__main__":
    main()
