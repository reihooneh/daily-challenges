"""Input layer: reads a Foucault test sheet safely and validates every number.

A sheet is plain text, one record per line, ``#`` starts a comment::

    mirror diameter=203.2 roc=1828.8 conic=-1 source=moving obstruction=0.18 wavelength=550
    zones  0 30 50 66 80 92 101.6
    set    0.00 0.62 1.67 2.88 4.21 5.37
    set    0.02 0.60 1.70 2.85 4.25 5.33
    stroke ring70 tool=0.35 length=0.10 offset=0.70 sweep=0.05

Lengths are millimetres; ``zones`` lists the Couder-mask edges, so ``n`` edges
make ``n - 1`` zones and every ``set`` holds one knife reading per zone.
Nothing in the file is ever executed: each token is checked against a fixed
grammar and every value against a physical range.
"""

from __future__ import annotations

import itertools
import math
import os
import stat
from dataclasses import dataclass, field

import numpy as np

from .optics import FloatArray, zone_radius

MAX_BYTES = 256 * 1024
MAX_LINES = 4000
MAX_ZONES = 40
MAX_SETS = 200
MAX_STROKES = 40
MAX_TOKEN = 64


class SheetError(ValueError):
    """A test sheet could not be read; the message names the line and the problem."""


@dataclass(frozen=True)
class StrokeSpec:
    """A polishing stroke, in units of the mirror radius."""

    name: str
    tool: float  # tool radius / mirror radius
    length: float  # half-travel of the back-and-forth stroke
    offset: float  # sideways offset of the stroke centre line
    sweep: float  # slow side-to-side wander (0 for a straight stroke)


@dataclass
class Sheet:
    diameter: float
    roc: float
    conic: float = -1.0
    source: str = "moving"
    obstruction: float = 0.0
    wavelength: float = 550.0
    noise: float = 0.0  # assumed tester scatter (mm) when there are too few sets
    edges: list[float] = field(default_factory=list)
    sets: list[list[float]] = field(default_factory=list)
    strokes: list[StrokeSpec] = field(default_factory=list)

    @property
    def radius(self) -> float:
        return self.diameter / 2.0

    @property
    def zone_radii(self) -> FloatArray:
        return np.array([zone_radius(a, b) for a, b in zip(self.edges[:-1], self.edges[1:], strict=True)])

    @property
    def table(self) -> FloatArray:
        return np.array(self.sets, dtype=np.float64)

    @property
    def focal_ratio(self) -> float:
        return self.roc / (2.0 * self.diameter)


_MIRROR_KEYS = {
    "diameter": (25.0, 2500.0),
    "roc": (50.0, 150000.0),
    "conic": (-10.0, 10.0),
    "obstruction": (0.0, 0.5),
    "wavelength": (350.0, 1100.0),
    "noise": (0.0, 5.0),
}
_STROKE_KEYS = {
    "tool": (0.1, 1.2),
    "length": (0.0, 0.8),
    "offset": (0.0, 1.0),
    "sweep": (0.0, 0.6),
}


def _number(token: str, where: str, lo: float = -1e6, hi: float = 1e6) -> float:
    if len(token) > MAX_TOKEN:
        raise SheetError(f"{where}: value is too long")
    try:
        value = float(token)
    except ValueError:
        raise SheetError(f"{where}: '{token[:20]}' is not a number") from None
    if not math.isfinite(value):
        raise SheetError(f"{where}: value must be finite")
    if not lo <= value <= hi:
        raise SheetError(f"{where}: {value:g} is outside {lo:g}..{hi:g}")
    return value


def _pairs(tokens: list[str], allowed: dict[str, tuple[float, float]], where: str) -> dict[str, float | str]:
    out: dict[str, float | str] = {}
    for tok in tokens:
        if "=" not in tok:
            raise SheetError(f"{where}: expected key=value, got '{tok[:20]}'")
        key, _, val = tok.partition("=")
        key = key.lower()
        if key in out:
            raise SheetError(f"{where}: '{key}' given twice")
        if key == "source":
            if val not in ("moving", "fixed"):
                raise SheetError(f"{where}: source must be moving or fixed")
            out[key] = val
            continue
        if key not in allowed:
            raise SheetError(f"{where}: unknown key '{key[:20]}'")
        lo, hi = allowed[key]
        out[key] = _number(val, f"{where} {key}", lo, hi)
    return out


def parse_sheet(text: str) -> Sheet:
    """Parse and validate a test sheet held in memory."""
    if len(text.encode("utf-8")) > MAX_BYTES:
        raise SheetError(f"sheet is larger than {MAX_BYTES} bytes")
    lines = text.splitlines()
    if len(lines) > MAX_LINES:
        raise SheetError(f"sheet has more than {MAX_LINES} lines")
    mirror: dict[str, float | str] | None = None
    edges: list[float] | None = None
    sets: list[list[float]] = []
    strokes: list[StrokeSpec] = []
    for number, raw in enumerate(lines, start=1):
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if any(ord(ch) < 32 and ch != "\t" for ch in line):
            raise SheetError(f"line {number}: control characters are not allowed")
        head, *rest = line.split()
        where = f"line {number}"
        head = head.lower()
        if head == "mirror":
            if mirror is not None:
                raise SheetError(f"{where}: only one mirror line is allowed")
            mirror = _pairs(rest, _MIRROR_KEYS, where)
        elif head == "zones":
            if edges is not None:
                raise SheetError(f"{where}: only one zones line is allowed")
            if not 3 <= len(rest) <= MAX_ZONES + 1:
                raise SheetError(f"{where}: give between 3 and {MAX_ZONES + 1} zone edges")
            edges = [_number(t, where, 0.0, 1250.0) for t in rest]
        elif head == "set":
            if len(sets) >= MAX_SETS:
                raise SheetError(f"{where}: more than {MAX_SETS} reading sets")
            sets.append([_number(t, where, -100.0, 100.0) for t in rest])
        elif head == "stroke":
            if len(strokes) >= MAX_STROKES:
                raise SheetError(f"{where}: more than {MAX_STROKES} strokes")
            if not rest:
                raise SheetError(f"{where}: a stroke needs a name")
            name = rest[0]
            if not (name.replace("-", "").replace("_", "").replace("@", "").replace(".", "").isalnum() and len(name) <= 24):
                raise SheetError(f"{where}: stroke names use letters, digits, - _ @ . (max 24)")
            kv = _pairs(rest[1:], _STROKE_KEYS, where)
            missing = {"tool", "length"} - kv.keys()
            if missing:
                raise SheetError(f"{where}: stroke needs {', '.join(sorted(missing))}")
            strokes.append(
                StrokeSpec(
                    name, float(kv["tool"]), float(kv["length"]), float(kv.get("offset", 0.0)), float(kv.get("sweep", 0.0))
                )
            )
        else:
            raise SheetError(f"{where}: unknown record '{head[:20]}'")
    if mirror is None or "diameter" not in mirror or "roc" not in mirror:
        raise SheetError("the sheet needs a mirror line with diameter= and roc=")
    if edges is None:
        raise SheetError("the sheet needs a zones line")
    if not sets:
        raise SheetError("the sheet needs at least one set of readings")
    sheet = Sheet(
        diameter=float(mirror["diameter"]),
        roc=float(mirror["roc"]),
        conic=float(mirror.get("conic", -1.0)),
        source=str(mirror.get("source", "moving")),
        obstruction=float(mirror.get("obstruction", 0.0)),
        wavelength=float(mirror.get("wavelength", 550.0)),
        noise=float(mirror.get("noise", 0.0)),
        edges=edges,
        sets=sets,
        strokes=strokes,
    )
    validate(sheet)
    return sheet


def validate(sheet: Sheet) -> None:
    """Cross-field checks that single-value ranges cannot catch."""
    if not 1.0 <= sheet.focal_ratio <= 40.0:
        raise SheetError(f"focal ratio f/{sheet.focal_ratio:.2f} is outside f/1..f/40")
    edges = sheet.edges
    if any(b <= a for a, b in itertools.pairwise(edges)):
        raise SheetError("zone edges must increase strictly")
    if edges[-1] > sheet.radius * (1 + 1e-9):
        raise SheetError("the last zone edge lies outside the mirror")
    zones = len(edges) - 1
    for i, row in enumerate(sheet.sets, start=1):
        if len(row) != zones:
            raise SheetError(f"set {i} has {len(row)} readings but there are {zones} zones")
    if (1.0 + sheet.conic) * sheet.radius**2 >= sheet.roc**2:
        raise SheetError("that conic constant cannot reach the edge of this mirror")


def read_sheet(path: str) -> Sheet:
    """Open a sheet from disk: regular files only, no symlinks, size-capped, strict UTF-8."""
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as exc:
        raise SheetError(f"cannot open '{path}': {exc.strerror}") from None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise SheetError(f"'{path}' is not a regular file")
        if info.st_size > MAX_BYTES:
            raise SheetError(f"'{path}' is larger than {MAX_BYTES} bytes")
        data = os.read(fd, MAX_BYTES + 1)
    finally:
        os.close(fd)
    if len(data) > MAX_BYTES:
        raise SheetError(f"'{path}' is larger than {MAX_BYTES} bytes")
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        raise SheetError(f"'{path}' is not valid UTF-8") from None
    return parse_sheet(text)


def format_sheet(sheet: Sheet) -> str:
    """Write a sheet back out (used by the simulator); parse_sheet(format_sheet(s)) round-trips."""
    out = [
        "# Foucault test sheet written by knifezone",
        f"mirror diameter={sheet.diameter:g} roc={sheet.roc:g} conic={sheet.conic:g} source={sheet.source} "
        f"obstruction={sheet.obstruction:g} wavelength={sheet.wavelength:g}" + (f" noise={sheet.noise:g}" if sheet.noise else ""),
        "zones " + " ".join(f"{e:g}" for e in sheet.edges),
    ]
    out += ["set " + " ".join(f"{v:.4f}" for v in row) for row in sheet.sets]
    out += [f"stroke {s.name} tool={s.tool:g} length={s.length:g} offset={s.offset:g} sweep={s.sweep:g}" for s in sheet.strokes]
    return "\n".join(out) + "\n"
