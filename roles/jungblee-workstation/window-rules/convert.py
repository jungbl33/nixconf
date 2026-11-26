"""Convert COSMIC's default floating exceptions to Niri window matches."""

import json
import sys
from pathlib import Path

import kdl
from lark import Lark, Transformer

# This is the data file's schema, not a general RON implementation. Unknown
# fields or syntax must fail an input update instead of losing conditions.
GRAMMAR = r"""
start: "[" [entry ("," entry)* [","]] "]"
entry: "(" field ("," field)* [","] ")"
?field: "appid" ":" string -> appid
      | "titles" ":" "[" [string ("," string)* [","]] "]" -> titles
string: ESCAPED_STRING
%import common.ESCAPED_STRING
%import common.WS
%ignore WS
%ignore /\/\/[^\n]*/
"""


class Exceptions(Transformer):
    def string(self, values):
        return json.loads(values[0])

    def appid(self, values):
        return "appid", values[0]

    def titles(self, values):
        return "titles", values

    def entry(self, fields):
        entry = dict(fields)
        if len(fields) != 2 or set(entry) != {"appid", "titles"}:
            raise ValueError("Each exception needs exactly one appid and titles field")
        if not entry["titles"]:
            raise ValueError("An exception must contain at least one title pattern")
        return entry

    def start(self, entries):
        if not entries:
            raise ValueError("The exception list must not be empty")
        return entries


def convert(text):
    entries = Lark(
        GRAMMAR, parser="lalr", transformer=Exceptions(), maybe_placeholders=False
    ).parse(text)
    # Both compositors use case-sensitive, unanchored Rust regex matching.
    # Preserve even an empty appid regex: it matches any app, not only no ID.
    matches = [
        kdl.Node("match", props={"app-id": entry["appid"], "title": title})
        for entry in entries
        for title in entry["titles"]
    ]
    document = kdl.Document(
        nodes=[
            kdl.Node(
                "window-rule", nodes=[*matches, kdl.Node("open-floating", args=[True])]
            )
        ]
    )
    return (
        "// Generated from pop-os/cosmic-comp data/tiling-exceptions.ron (GPL-3.0).\n"
        "// The original data and license are beside this file; edit the Nix source.\n"
        + str(document)
    )


if __name__ == "__main__":
    print(convert(Path(sys.argv[1]).read_text(encoding="utf-8")), end="")
