"""``build_arch``: a paved forecourt with a stone arch standing in it, and the places that name it, as an ``EditList``."""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any

from designer.blocks import AIR
from designer.builders.base import Palette
from designer.coords import int_coords, whole_int
from designer.edits import EditList, Fill
from designer.region import Bounds
from designer.world_index import Location, NamedRegion

REGION_TAG = "plot_gate"


@dataclass(frozen=True)
class ArchSpec:
    """The arch runs along x and is walked along z: ``stand`` is north of it, so a player there faces away from the opening.

    ``floor`` is the paved footprint, solid ``fill_depth`` blocks deep ending at ``floor_y``, with ``clearance`` air above it.
    The region the toolkit names ``name`` is the whole of that column grown by ``margin`` on every side.
    """

    name: str
    world: str
    location: str
    floor_y: int
    floor_x: tuple[int, int]
    floor_z: tuple[int, int]
    opening_x: tuple[int, int]
    arch_z: tuple[int, int]
    opening_height: int
    pier: int
    lintel: int
    stand: tuple[int, int]
    yaw: int
    margin: int
    clearance: int
    fill_depth: int

    @classmethod
    def from_dict(cls, data: Mapping[str, Any]) -> ArchSpec:
        fields = ("name", "world", "location", "floor_y", "floor", "arch", "stand", "yaw", "margin", "clearance", "fill_depth")
        if missing := [k for k in fields if k not in data]:
            raise ValueError(f"arch spec is missing {missing}")
        try:
            floor, arch = data["floor"], data["arch"]
            pair = "must be two integers"
            spec = cls(
                str(data["name"]), str(data["world"]), str(data["location"]), whole_int(data["floor_y"], "floor_y must be an integer"),
                int_coords((floor["min"][0], floor["max"][0]), f"floor x {pair}"), int_coords((floor["min"][1], floor["max"][1]), f"floor z {pair}"),
                int_coords(arch["opening_x"], f"opening_x {pair}"), int_coords(arch["z"], f"arch z {pair}"),
                whole_int(arch["opening_height"], "opening_height must be an integer"), whole_int(arch["pier"], "pier must be an integer"),
                whole_int(arch["lintel"], "lintel must be an integer"), int_coords(data["stand"], f"stand {pair}"), whole_int(data["yaw"], "yaw must be an integer"),
                whole_int(data["margin"], "margin must be an integer"), whole_int(data["clearance"], "clearance must be an integer"),
                whole_int(data["fill_depth"], "fill_depth must be an integer"),
            )
        except (TypeError, KeyError, IndexError) as e:
            raise ValueError(f"arch spec is malformed: {e!r}") from e
        spec.validate()
        return spec

    def validate(self) -> None:
        for what, (low, high) in (("floor x", self.floor_x), ("floor z", self.floor_z), ("opening_x", self.opening_x), ("arch z", self.arch_z)):
            if low > high:
                raise ValueError(f"{what} runs from {low} to {high}")
        for what, value in (("opening_height", self.opening_height), ("pier", self.pier), ("lintel", self.lintel), ("fill_depth", self.fill_depth)):
            if value < 1:
                raise ValueError(f"{what} must be at least 1, got {value}")
        if self.margin < 3:
            raise ValueError(f"margin must be at least 3, got {self.margin}")
        if self.clearance < self.opening_height + self.lintel + self.margin:
            raise ValueError(f"clearance {self.clearance} leaves the arch and its margin short of air above the floor")
        if self.opening_x[1] - self.opening_x[0] + 1 < 3:
            raise ValueError("the opening must be at least 3 blocks wide, so a player walks through it")
        x0, x1, z0, z1 = self.floor_x[0], self.floor_x[1], *self.floor_z
        if self.opening_x[0] - self.pier < x0 or self.opening_x[1] + self.pier > x1:
            raise ValueError("the arch's piers lie outside the floor")
        if self.arch_z[0] < z0 or self.arch_z[1] > z1:
            raise ValueError("the arch lies outside the floor")
        if not (x0 <= self.stand[0] <= x1 and z0 <= self.stand[1] < self.arch_z[0]):
            raise ValueError("stand must be on the floor in front of the arch, north of its first row")
        if not self.opening_x[0] <= self.stand[0] <= self.opening_x[1]:
            raise ValueError("stand must be in line with the opening")

    def exit_box(self) -> Bounds:
        """The opening of the arch, which a player walks into to go back."""
        return Bounds(
            (self.opening_x[0], self.floor_y + 1, self.arch_z[0]), (self.opening_x[1], self.floor_y + self.opening_height, self.arch_z[1]),
        )

    def column(self) -> Bounds:
        return Bounds(
            (self.floor_x[0], self.floor_y - self.fill_depth + 1, self.floor_z[0]), (self.floor_x[1], self.floor_y + self.clearance, self.floor_z[1]),
        )

    def region(self) -> NamedRegion:
        box = self.column().expand(self.margin)
        return NamedRegion(self.name, self.world, box.min, box.max, [REGION_TAG])

    def standing(self) -> Location:
        return Location(self.location, self.world, (self.stand[0], self.floor_y + 1, self.stand[1]), self.yaw, 0)


def build_arch(spec: ArchSpec, palette: Palette) -> EditList:
    """The floor, the air over it, two piers and a lintel, the location ``spec.location`` and the region ``spec.name`` tagged ``plot_gate``."""
    column, opening = spec.column(), spec.exit_box()
    (x0, _, z0), (x1, ytop, z1) = column.min, column.max
    floor = Bounds((x0, column.min[1], z0), (x1, spec.floor_y, z1))
    air = Bounds((x0, spec.floor_y + 1, z0), (x1, ytop, z1))
    left = Bounds((opening.min[0] - spec.pier, opening.min[1], opening.min[2]), (opening.min[0] - 1, opening.max[1] + spec.lintel, opening.max[2]))
    right = Bounds((opening.max[0] + 1, opening.min[1], opening.min[2]), (opening.max[0] + spec.pier, opening.max[1] + spec.lintel, opening.max[2]))
    top = Bounds((left.min[0], opening.max[1] + 1, opening.min[2]), (right.max[0], opening.max[1] + spec.lintel, opening.max[2]))
    ops = [
        Fill(floor, palette.block("floor")), Fill(air, AIR),
        Fill(left, palette.block("wall")), Fill(right, palette.block("wall")), Fill(top, palette.block("wall_trim")),
    ]
    return EditList(spec.world, ops, {"locations": [spec.standing().to_json()], "regions": [spec.region().to_json()]})
