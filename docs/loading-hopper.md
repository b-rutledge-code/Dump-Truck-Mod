# Loading hopper

A multi-floor 2D tile structure at preset map sites. A dump truck drives through the bay and sits under the chute.

## Layout

| Role | Implementation |
|------|----------------|
| Frame, bin, chute, upper deck, rails | `hopper_2d_*` tiles from `bake_2d_tiles.py` → `pack_2d_tiles.py` |
| Legs / collision | Blocker tiles with `solid` on column feet |
| Upper deck | Walk ring at z=3; outer-ring cells use `transparentFloor` |

## Footprint (anchor = bay center, ground)

- Columns at x = ±2.40 m, y = ±3.30 m. Ends stay open under the header (clearance about 4.26 m).
- Upper deck is a walk ring around the hopper opening, 0.82 m outside the columns, with a closed rail.
- Chute underside at 3.65 m, outlet 0.82 m square, centered on the bay.
- Bay clear width about 4.58 m.

| Floor | Squares (relative to anchor) | Content |
|-------|------------------------------|---------|
| z=0 | column feet (±2,±3) and (±2,0); open N/S bay | Concrete + low posts; Fill panel on -X,+Y column; vanilla `overlay_grime_wall_01_*` multiply-baked into fz=0 sprites (metal: bottom-weighted + vertical streaks; concrete: soft even stain) |
| z=1 | same column XY | Mid posts / X-brace reads |
| z=2 | column XY + bin footprint | Upper frame + bin body |
| z=3 | deck ring (rim XY; opening center empty) | `solidfloor` + rails |

Cell table: [`LoadingHopper2dCells.lua`](../Contents/mods/DumpTruckGravelMod/42.20/media/lua/shared/DumpTruck/LoadingHopper2dCells.lua). Pipeline: [`hopper-mesh-tileset.md`](hopper-mesh-tileset.md).

## Operation

The control is on the outer south (+Y) face of the -X, +Y column (world offset (-3, +3) from the bay centre, the square `DumpTruckHopper.PANEL_DX/DY` points at), at chest height, so you stand at the drive-through end looking into the bay. On foot, right-click any hopper tile. When a dump truck is sitting under the chute and the bed has room, Fill bed walks you up to the control and runs a timed action. Gravel bags go into the bed as the bar advances. The time scales with how many bags this pour moves. Without a dump truck in the bay, or with a full bed, the option is not offered.

Fill needs power on the panel square — the same rule as a fuel pump: `hasGridPower()`, or `AllowExteriorGenerator` with `haveElectricity()`. Without power the menu shows Fill bed (no power) and an in-progress pour stops.

The hopper holds 600 gravel bags on the flood anchor (`modData.hopperBags` on `DumpTruck.Hopper2dAnchorSprite`). A full truck bed is 200 bags, so the stock covers three full refills. Each pour fills empty sacks in the bed first, then adds new gravel bags into leftover weight room. It moves `min(those slots, bags left in the hopper)`. When the stock is empty, Fill bed is not offered. Restocking is out of scope; an empty hopper stays empty.

### Mouth gravel indicator

Stock drives a thin gravel surface inside the bin cavity. Bag-count bands pick the plane: `>400` high (~67%+), `>200` mid (~34%), `>100` low (~17%), `>0` very-low (funnel), `0` empty. Each plane is a set of per-cell `hopper_gravel_*` objects at `fz=2`, baked from a gravel disc inside the hopper mesh so the rim and near walls cut the silhouette. Cell layout and shimmer frames live in `LoadingHopperGravelCells.lua` (from `pack_gravel_planes.py`). `DumpTruckHopper.syncGravelVisual` places or clears those objects after stock writes and after a flood stamp, and leaves them alone when the plane is unchanged.

A fill that changes hopper stock starts the client crawl on that hopper square. The client cycles three frames per cell for the pour and about 4 seconds after the last bag, then settles. High is a center-weighted UV noise crawl; mid and low add light inward circular ripples on top of that noise. Very-low stays visual-only with no ripple treatment. Idle clients leave that crawl off.

Stepping away, the truck leaving the bay, lost power, a full bed, or an empty hopper stops the pour. Bags already loaded stay in the bed. Fill sound is `DumpTruckHopper.FILL_SOUND`.

Interior deck floors are a blue `industry_01_37` grate on the baked walk footprint, with an opaque underlay in the grate holes so elevated tiles meet; the stamp stays inside the walk so the bin mouth stays open. Outer-ring edge squares keep the trimmed painted walkway.

## Placement

Preset sites in `DumpTruck.PresetTowerSites` flood once per world when a player is nearby and the footprint chunks are loaded (`PresetTowers.lua` → `DumpTruck.placePresetSite` / `DumpTruck.floodAt`). The flood places `hopper_2d_*` cells from `LoadingHopper2dCells.lua` and sets the invisible anchor `DumpTruck.Hopper2dAnchorSprite`. Site flood clears leftover `loading_hopper_*` objects in the clear radius.

## Build

```bash
cd models/loading-hopper
python3 generate_hopper.py
blender --background --python bake_2d_tiles.py
python3 pack_2d_tiles.py
python3 pack_gravel_planes.py
# install 42.20 + common into ~/Zomboid/mods/DumpTruckGravelMod
```

`mod.info`: `tiledef=hopper_2d 4732`, `tiledef=hopper_gravel 4733`. Texturepack: `media/texturepacks/DumpTruckGravelMod.pack` (built from `texturepacks_src/{hopper_2d,hopper_gravel,pour}`).

## Notes

- Mesh → tileset pipeline: [`hopper-mesh-tileset.md`](hopper-mesh-tileset.md).
- Dig + flood results: [`hopper-2d-digs.md`](hopper-2d-digs.md).
- `generate_hopper.py` / FBX kept as art reference for the 2D look.

## Out of scope

- Stairs and a feed belt
- Hopper restock after the 600 bags are spent
- Workshop release / `42.13/` mirror
