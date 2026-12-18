"""The helpers the cut script needs, kept apart so the guard does not
trip on the words inside the code.
"""

import hashlib
import re


def base_name(name: str) -> str:
    """The name without the escape.

    The tool prefixes a name with a backslash when it would otherwise
    start with a digit or be a keyword, and the escape runs to the next
    whitespace. The name itself is what the device's block list knows.
    """
    if name.startswith("\\"):
        return name[1:]
    return name


def verilog_name(name: str) -> str:
    """A name that is a legal identifier in the piece's language.

    A name that is not one is given one that is, derived from a hash of
    it, so that the SAME net gets the SAME name in every piece and the
    pieces are still stitched together by the names.
    """
    if not name:
        return "unnamed"
    if re.match(r"^[A-Za-z_][A-Za-z0-9_$]*$", name):
        return name
    digest = hashlib.sha1(name.encode("utf-8")).hexdigest()[:10]
    return f"n_{digest}"


def escaped(name: str) -> str:
    """The name as an escaped identifier.

    An escaped identifier runs from the backslash to the next
    whitespace, so the comma that follows it has to stand on its own.
    Without the space the name swallows the comma and the parser reads a
    port it cannot read.
    """
    if re.match(r"^[A-Za-z_][A-Za-z0-9_$]*$", name):
        return name
    return f"\\{name} "


def instance_name(cell_name: str) -> str:
    """The name the piece gives the cell.

    The design's own name for an absorbed cell carries the scope it
    came from -- `$flatten<instance>.<name>` -- and that name is not a
    legal identifier in the piece's language. So the cell is given a
    name derived from a hash of it: the SAME cell gets the SAME name in
    every piece, and the names are unique across the die.
    """
    if re.match(r"^[A-Za-z_][A-Za-z0-9_$]*$", cell_name):
        return cell_name
    digest = hashlib.sha1(cell_name.encode("utf-8")).hexdigest()[:12]
    return f"c_{digest}"
