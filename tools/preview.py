#!/usr/bin/env python3
"""Shaded 2D preview of a geoform world, before you play it.

Reads the pregenerated grid that geoform stores in
<world>/geoform/ (tectonic_rivers/ in worlds made before the mod was
renamed) and draws a shaded relief map: hypsometric colours,
hillshading, sea depth, lakes, rivers, active volcanoes and a coordinate grid
in world nodes (north up). The crags and height limits that the mapgen
adds on top of the grid are drawn too (--no-crags leaves them out).

If the world has no grid yet, or you only give a seed, the script runs
Luanti headless once to pregenerate it (a few seconds), then stops the
server before any map is generated.

Examples
  # an existing world (or one you created in the menu but never opened)
  python3 preview.py ~/.minetest/worlds/myworld

  # try a seed (in new worlds the seed is the plate time: 0 = one
  # supercontinent, 1000 = drifted apart, 2000 = together again, ...):
  # creates a world you can play in
  python3 preview.py --seed 12345 --world ~/.minetest/worlds/seed12345

  # quick look at a seed in a throwaway folder, with plate boundaries
  python3 preview.py --seed 777 --plates -o seed777.png

Needs Python 3 with numpy and Pillow; zstd decompression uses the
`zstandard` module if installed, otherwise the `zstd` command.
"""

import argparse
import json
import os
import random
import shutil
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image, ImageDraw, ImageFont

MOD_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAPS = {  # name: (numpy dtype, as packed by pregenerate.lua)
    "dem": ">i2", "lakes": ">i2", "rivers": ">u4", "geo": "u1", "plate": "u1",
}


# ---------------------------------------------------------------------------
# Settings and Luanti
# ---------------------------------------------------------------------------

def ground_heat(heat_map, rel, chill, wconf):
    """Biome heat at the ground, as the mapgen works it out: sea-level heat
    minus the altitude chill (the stronger alpine lapse rate, 0.24 per node,
    in worlds with alpine_snow)."""
    vs = float(wconf.get("vertical_scale", 1))
    if wconf.get("alpine_snow") == "true":
        chill = 0.24
    return heat_map - 50 - np.clip(rel - 20, 0, None) * chill / vs


def read_conf(path):
    """Minimal Luanti settings-file reader (key = value lines)."""
    out = {}
    if path and os.path.isfile(path):
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    k, v = line.split("=", 1)
                    out[k.strip()] = v.strip()
    return out


def default_config():
    for p in (os.path.expanduser("~/.minetest/minetest.conf"),
              os.path.expanduser("~/.luanti/luanti.conf"),
              os.path.join(MOD_DIR, "..", "..", "minetest.conf")):
        if os.path.isfile(p):
            return os.path.abspath(p)
    return None


def world_grid(world):
    """The world's grid folder: geoform/, or tectonic_rivers/ in worlds made
    before the mod was renamed."""
    new, old = os.path.join(world, "geoform"), os.path.join(world, "tectonic_rivers")
    if os.path.isfile(os.path.join(old, "meta.json")) and not os.path.isfile(os.path.join(new, "meta.json")):
        return old
    return new


def world_conf(world):
    """The world's settings snapshot: geoform.conf, or tectonic_rivers.conf."""
    new, old = os.path.join(world, "geoform.conf"), os.path.join(world, "tectonic_rivers.conf")
    if os.path.isfile(old) and not os.path.isfile(new):
        return old
    return new


def pregenerate(world, args):
    """Run Luanti headless on `world` until geoform has saved its grid."""
    exe = shutil.which(args.luanti) or args.luanti
    if not os.path.exists(exe):
        sys.exit(f"Luanti not found ('{args.luanti}'); pass --luanti /path/to/luanti")
    conf = read_conf(args.config or default_config())
    conf.update({
        "geoform_pregen_only": "true",
        "server_announce": "false",
        "port": str(random.randint(40000, 60000)),
        "bind_address": "127.0.0.1",
        "enable_ipv6": "false",
    })
    if args.seed is not None:
        conf["fixed_map_seed"] = str(args.seed)
    for kv in args.set:
        k, _, v = kv.partition("=")
        conf[k.strip()] = v.strip()
    fd, tmpconf = tempfile.mkstemp(suffix=".conf", prefix="trpreview_")
    with os.fdopen(fd, "w") as f:
        for k, v in conf.items():
            f.write(f"{k} = {v}\n")
    log = os.path.join(world, "trpreview.log")
    print(f"Pregenerating the grid with {exe} (this takes a few seconds)...")
    try:
        r = subprocess.run([exe, "--server", "--world", world, "--config", tmpconf,
                            "--logfile", log], stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=args.timeout)
    except subprocess.TimeoutExpired:
        sys.exit(f"Luanti did not finish within {args.timeout} s; see {log}")
    finally:
        os.unlink(tmpconf)
    if not os.path.isfile(os.path.join(world_grid(world), "meta.json")):
        sys.exit(f"No grid was written (exit code {r.returncode}); see {log}")


def new_world(path, args):
    os.makedirs(path, exist_ok=True)
    mt = os.path.join(path, "world.mt")
    if not os.path.isfile(mt):
        with open(mt, "w") as f:
            f.write(f"gameid = {args.game}\nbackend = sqlite3\n"
                    "player_backend = sqlite3\nauth_backend = sqlite3\n"
                    "load_mod_geoform = true\n")
    wm = os.path.join(path, "worldmods")
    if not args.no_link and not os.path.exists(os.path.join(wm, "geoform")):
        # Only needed if the mod is not installed where Luanti finds it.
        os.makedirs(wm, exist_ok=True)
        os.symlink(MOD_DIR, os.path.join(wm, "geoform"))


# ---------------------------------------------------------------------------
# Grid
# ---------------------------------------------------------------------------

def zstd_decompress(data):
    try:
        import zstandard
        return zstandard.ZstdDecompressor().decompress(data, max_output_size=1 << 31)
    except ImportError:
        r = subprocess.run(["zstd", "-d", "-c"], input=data, capture_output=True)
        if r.returncode != 0:
            sys.exit("Cannot decompress: install `zstandard` (pip) or the zstd tool")
        return r.stdout


def load_grid(world):
    d = world_grid(world)
    with open(os.path.join(d, "meta.json")) as f:
        meta = json.load(f)
    X, Y = meta["X"], meta["Y"]
    maps = {}
    for name in ("heat", "humidity", "rain", "canyon", "wetup", "crag"):  # optional maps, newer worlds only
        fn = os.path.join(d, name + ".bin")
        if os.path.isfile(fn):
            with open(fn, "rb") as f:
                raw = zstd_decompress(f.read())
            maps[name] = np.frombuffer(raw, dtype="u1").astype(np.float64).reshape(Y, X)
    for name, dt in MAPS.items():
        with open(os.path.join(d, name + ".bin"), "rb") as f:
            raw = zstd_decompress(f.read())
        maps[name] = np.frombuffer(raw, dtype=dt).astype(np.float64).reshape(Y, X)
    wconf = read_conf(world_conf(world))
    return maps, meta, wconf


# ---------------------------------------------------------------------------
# Crags (added by the mapgen on top of the grid; see grid.lua). The engine's
# value noise is reproduced here so the same ranges come out jagged.
# ---------------------------------------------------------------------------

def _hash2(x, y, seed):
    # noise2d() from Luanti's noise.cpp, in 32-bit unsigned arithmetic
    n = (1619 * x + 31337 * y + 1013 * np.int64(seed)) & 0x7fffffff
    n = n.astype(np.uint64)
    n = (n >> np.uint64(13)) ^ n
    t = (n * n) & np.uint64(0xffffffff)
    t = (t * np.uint64(60493) + np.uint64(19990303)) & np.uint64(0xffffffff)
    n = (n * t + np.uint64(1376312589)) & np.uint64(0x7fffffff)
    return 1.0 - n.astype(np.float64) / 0x40000000


def value_noise(x, z, seed, spread, octaves, persist):
    """Fractal 2D value noise (eased), as ValueNoiseMap / NoiseFractal2D."""
    x = np.asarray(x, dtype=np.float64) / spread
    z = np.asarray(z, dtype=np.float64) / spread
    out = np.zeros(np.broadcast(x, z).shape)
    f, g = 1.0, 1.0
    for o in range(octaves):
        xs, zs = x * f, z * f
        x0, z0 = np.floor(xs), np.floor(zs)
        u, v = xs - x0, zs - z0
        u = u * u * u * (u * (6 * u - 15) + 10)
        v = v * v * v * (v * (6 * v - 15) + 10)
        x0, z0 = x0.astype(np.int64), z0.astype(np.int64)
        sd = seed + o
        a = _hash2(x0, z0, sd) + (_hash2(x0 + 1, z0, sd) - _hash2(x0, z0, sd)) * u
        b = _hash2(x0, z0 + 1, sd) + (_hash2(x0 + 1, z0 + 1, sd) - _hash2(x0, z0 + 1, sd)) * u
        out += g * (a + (b - a) * v)
        f *= 2
        g *= persist
    return out


def _smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def world_seed_offset(world, wconf=None):
    if wconf and str(wconf.get("timeline", "false")).lower() == "true":
        # timeline worlds: the planet number seeds everything (init.lua)
        planet = int(float(wconf.get("planet", 0)))
        return ((planet * 7919 + 104729) % 2147483647) % 1073741824
    seed = "0"
    try:
        with open(os.path.join(world, "map_meta.txt")) as f:
            for line in f:  # the world's own seed, not a noise's (indented)
                if line.startswith("seed") and "=" in line:
                    seed = line.split("=", 1)[1].strip()
    except OSError:
        pass
    try:
        return int(seed[-9:]) % 1073741824
    except ValueError:
        return 0


def upsample(a, k, linear):
    """k pixels per grid cell; pixel i sits at cell i / k (grid points on
    every k-th pixel), like the nodes between grid points in the game."""
    if not linear:
        return np.repeat(np.repeat(a, k, 0), k, 1)
    Y, X = a.shape
    out = np.empty((Y * k, X * k), dtype=np.float32)
    t = np.arange(X * k) / k
    i0 = np.minimum(t.astype(int), X - 1)
    i1 = np.minimum(i0 + 1, X - 1)
    ft = (t - i0).astype(np.float32)
    rows = a[:, i0] * (1 - ft) + a[:, i1] * ft  # (Y, X*k)
    t = np.arange(Y * k) / k
    j0 = np.minimum(t.astype(int), Y - 1)
    j1 = np.minimum(j0 + 1, Y - 1)
    fz = (t - j0).astype(np.float32)[:, None]
    for c in range(0, Y * k, 512):  # in strips, to keep memory down
        sl = slice(c, c + 512)
        out[sl] = rows[j0[sl]] * (1 - fz[sl]) + rows[j1[sl]] * fz[sl]
    return out


def add_crags(dem, water, cone, x0, z0, cell, wconf, seed_off, sea, creek=None, cragmap=None):
    """dem: heights at pixels (node x = x0 + i * cell). Adds the crags and
    the max_height / max_depth limits in place, as grid.lua does."""
    vs = float(wconf.get("vertical_scale", 1))
    amp = 70 * vs * float(wconf.get("crags", 0))
    lo, hi = 170 * vs, 400 * vs
    maxh, maxd = float(wconf.get("max_height", 0)), float(wconf.get("max_depth", 0))
    if amp > 0:
        e = _smooth(lo, hi, dem - np.float32(sea)).astype(np.float32)
        # water fade: at preview scale only the pixels next to water
        near = water.copy()
        near[1:] |= water[:-1]; near[:-1] |= water[1:]
        near[:, 1:] |= water[:, :-1]; near[:, :-1] |= water[:, 1:]
        e[near] *= min(1.0, cell / 18)
        e[water | cone] = 0
        if creek is not None:
            e[creek] *= 0.75
        jj, ii = np.nonzero(e > 0)
        if len(jj):
            x = x0 + ii * cell
            z = z0 + jj * cell
            J = value_noise(x, z, seed_off + 7101, 1800, 2, 0.5)
            if cragmap is not None:  # tectonic: young, glacier-carved ranges
                w = e[jj, ii] * cragmap[jj, ii] / 255 * (0.75 + 0.25 * _smooth(-0.4, 0.4, J))
            else:
                w = e[jj, ii] * _smooth(-0.2, 0.3, J)
            k = w > 0
            jj, ii, x, z, w = jj[k], ii[k], x[k], z[k], w[k]
            c, s = np.cos(0.47), np.sin(0.47)
            a = np.clip(1 - np.abs(value_noise(x * c - z * s, x * s + z * c, seed_off + 7102, 90, 3, 0.45)), 0, None)
            c, s = np.cos(1.09), np.sin(1.09)
            r = np.clip(1 - np.abs(value_noise(x * c - z * s, x * s + z * c, seed_off + 7103, 28, 2, 0.4)), 0, None)
            a = a ** 3
            v = 0.75 * a + 0.45 * r ** 4 * (0.35 + 0.65 * a)
            dem[jj, ii] += np.floor(amp * w * v + 0.5)
    if maxh > 0:
        s0, soft = maxh - 80, 80.0
        top = dem > s0
        dem[top] = np.minimum(maxh, np.floor(s0 + soft * (1 - np.exp(-(dem[top] - s0) / soft)) + 0.5))
    if maxd > 0:
        np.maximum(dem, -maxd, out=dem)
    return dem


# ---------------------------------------------------------------------------
# Drawing
# ---------------------------------------------------------------------------

LAND = [  # height above sea (nodes) -> colour
    (0, (88, 132, 72)), (25, (104, 150, 80)), (70, (140, 166, 92)),
    (130, (180, 172, 112)), (200, (160, 130, 96)), (290, (134, 112, 96)),
    (380, (170, 162, 156)), (460, (232, 232, 236)), (600, (255, 255, 255)),
]
SEA = [(0, (96, 160, 205)), (-20, (62, 120, 186)), (-80, (34, 78, 150)),
       (-200, (18, 44, 104)), (-400, (10, 26, 70))]


def ramp(h, stops):
    hs = np.array([s[0] for s in stops], dtype=float)
    cs = np.array([s[1] for s in stops], dtype=float)
    if hs[0] > hs[-1]:
        hs, cs = hs[::-1], cs[::-1]
    out = np.empty(np.shape(h) + (3,), dtype=np.float32)
    for k in range(3):
        out[..., k] = np.interp(h, hs, cs[:, k])
    return out


def hillshade(dem, cell, exaggerate):
    gz, gx = np.gradient((dem * (exaggerate / cell)).astype(np.float32))
    # Light from the north-west (-x, +z), 40 degrees up. Rows run along +z
    # (north); the image is flipped afterwards so north is up.
    alt = np.radians(40)
    h = np.cos(alt) * np.sqrt(0.5)
    lx, lz, ly = -h, h, np.sin(alt)
    nx, nz = -gx, -gz  # horizontal part of the surface normal (downhill)
    norm = np.sqrt(nx * nx + nz * nz + 1)
    return (nx * lx + nz * lz + ly) / norm


def render(maps, meta, wconf, args):
    dem, lakes, riv, geo, plate = (maps[k] for k in ("dem", "lakes", "rivers", "geo", "plate"))
    riv_cells = riv  # rivers are drawn at grid resolution, then smoothed
    X, Y = meta["X"], meta["Y"]
    bs = float(meta.get("blocksize") or wconf.get("blocksize", 15))
    sea = args.sea
    maps = dict(maps)
    cell = bs
    # Crags are finer than a grid cell: draw at the output resolution.
    k = args.scale if float(wconf.get("crags", 0)) > 0 and not args.no_crags else 1
    if k > 1 or float(wconf.get("max_height", 0)) > 0:
        if k > 1:
            need = ["lakes", "rivers", "geo"] + (["plate"] if args.plates else [])
            if "crag" in maps:
                need.append("crag")
            if args.view != "relief":
                need += ["heat", "humidity", "rain"]
            for name in list(maps):
                if name not in need and name != "dem":
                    del maps[name]  # not drawn: no need to enlarge it
            maps.setdefault("plate", np.zeros((1, 1)))
            for name in need:
                if name in maps:
                    maps[name] = upsample(maps[name].astype(np.float32), k, name in ("lakes", "crag"))
            dem = upsample(dem.astype(np.float32), k, True)
            cell = bs / k
        else:
            dem = dem.copy()
        lakes, riv, geo, plate = (maps[n] for n in ("lakes", "rivers", "geo", "plate"))
        center = str(wconf.get("center", "true")).lower() != "false"
        x0 = -bs * X / 2 if center else 0
        z0 = -bs * Y / 2 if center else 0
        minc = float(wconf.get("min_catchment", 1200)) / (bs * bs)
        # In the game crags fade within ~18 nodes of a channel. A creek is a
        # thin line through its cell, so only lakes and big rivers mask a
        # whole cell here; cells with a creek get somewhat lower crags.
        water = ((riv >= 60 * minc) | (lakes > dem + 0.5)) & (dem > sea)
        creek = (riv >= minc) & ~water
        cone = (geo.astype(np.int64) & 2) != 0
        dem = add_crags(dem, water, cone, x0, z0, cell, wconf, args.seed_offset, sea, creek,
                        maps.get("crag"))
    rel = dem - sea

    shade = hillshade(dem, cell, args.exaggerate)
    flat = hillshade(np.zeros((2, 2)), bs, 1)[0, 0]
    shade = np.clip(shade / flat, 0.35, 1.45)

    view = args.view
    if view != "relief" and "rain" not in maps:
        sys.exit("This world has no climate maps (made before the climate model); "
                 "use --regen to rebuild its grid, or --view relief")
    if view == "rain":
        rain = maps["rain"] / 50  # 1 = average over land
        lr = np.log2(np.clip(rain, 0.05, 8))
        base = ramp(lr, [(-4, (150, 90, 40)), (-2, (205, 165, 90)), (-0.5, (220, 215, 140)),
                         (0, (150, 200, 110)), (1, (50, 150, 80)), (2, (30, 110, 140)),
                         (3, (40, 60, 160))])
    elif view == "heat":
        # biome heat at the ground: sea-level heat minus the altitude chill
        chill = float(wconf.get("altitude_chill", args.chill))
        heat = ground_heat(maps["heat"], rel, chill, wconf)
        base = ramp(heat, [(-10, (240, 240, 255)), (10, (120, 160, 230)), (30, (100, 190, 200)),
                           (50, (150, 200, 110)), (70, (235, 200, 90)), (90, (220, 110, 50)),
                           (110, (170, 40, 30))])
    elif view == "climate":
        # rough biome look: cold = white/blue-grey, dry = tan, wet = deep green
        chill = float(wconf.get("altitude_chill", args.chill))
        heat = ground_heat(maps["heat"], rel, chill, wconf)
        hum = maps["humidity"]
        dry = ramp(heat, [(0, (200, 200, 200)), (40, (190, 170, 120)), (80, (225, 195, 130))])
        wet = ramp(heat, [(0, (150, 170, 160)), (40, (60, 120, 60)), (80, (30, 110, 50))])
        t = np.clip((hum - 15) / 70, 0, 1)[..., None]
        base = dry * (1 - t) + wet * t
        base[heat < 8] = (245, 245, 250)
    else:
        base = ramp(rel, LAND)
    img = base
    del base
    img *= shade[..., None]
    # closed basins below sea level that the sea does not reach (geo bit 128)
    inland = (geo.astype(np.int64) & 128) != 0
    ocean = (rel < 0) & ~inland
    img[ocean] = ramp(rel[ocean], SEA) * (0.85 + 0.15 * shade[ocean][..., None])

    lake = (lakes > dem + 0.5) & ((lakes > sea) | inland) & ~ocean
    # dry ground below sea level: pale, salt-crusted flats
    low = inland & (rel < 0) & ~lake
    img[low] = img[low] * 0.5 + np.array((232, 224, 200)) * 0.5
    img[lake] = (70, 130, 200)

    # Rivers: flow is catchment in grid cells; same threshold as the mapgen.
    minc = float(wconf.get("min_catchment", 1200)) / (bs * bs)
    if riv_cells is riv:
        r = (riv >= minc) & ~ocean & ~lake
        t = np.clip(np.log(riv / minc + 1) / np.log(400), 0.25, 1)[..., None]
        img[r] = img[r] * (1 - t[r]) + np.array((40, 95, 200)) * t[r]
    else:
        # river strength per grid cell, enlarged smoothly like the old image
        rc = riv_cells
        a = np.where(rc >= minc, np.clip(np.log(rc / minc + 1) / np.log(400), 0.25, 1), 0)
        a = np.asarray(Image.fromarray(a.astype(np.float32), "F").resize(
            (img.shape[1], img.shape[0]), Image.BILINEAR), dtype=np.float32)
        a = np.clip(a, 0, 1)
        a[ocean | lake] = 0
        img *= (1 - a)[..., None]
        img += a[..., None] * np.array((40, 95, 200), dtype=np.float32)

    if args.plates:
        pb = (plate != np.roll(plate, 1, 0)) | (plate != np.roll(plate, 1, 1))
        img[pb] = img[pb] * 0.45 + np.array((230, 40, 40)) * 0.55

    img = np.clip(img, 0, 255).astype(np.uint8)[::-1]  # north (+z) up
    s = args.scale
    im = Image.fromarray(img)
    if im.size != (X * s, Y * s):
        im = im.resize((X * s, Y * s), Image.LANCZOS if s > 1 else Image.NEAREST)
    im = im.convert("RGBA")
    overlay = Image.new("RGBA", im.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)
    try:
        font = ImageFont.load_default(size=max(11, 6 * s))
    except TypeError:
        font = ImageFont.load_default()

    center = str(wconf.get("center", "true")).lower() != "false"
    ox = bs * X / 2 if center else 0
    oz = bs * Y / 2 if center else 0

    def to_px(wx, wz):  # world node coords -> image pixel
        return (wx + ox) / bs * s, (Y - (wz + oz) / bs) * s

    # Coordinate grid every `step` nodes, labelled.
    span = bs * max(X, Y)
    step = next(v for v in (500, 1000, 2000, 2500, 5000, 10000) if span / v <= 12)
    for wx in np.arange(np.ceil(-ox / step) * step, X * bs - ox + 1, step):
        px, _ = to_px(wx, 0)
        draw.line([(px, 0), (px, im.height)], fill=(255, 255, 255, 70), width=1)
        draw.text((px + 3, 3), f"x={int(wx)}", fill=(255, 255, 255), font=font,
                  stroke_width=2, stroke_fill=(0, 0, 0))
    for wz in np.arange(np.ceil(-oz / step) * step, Y * bs - oz + 1, step):
        _, py = to_px(0, wz)
        draw.line([(0, py), (im.width, py)], fill=(255, 255, 255, 70), width=1)
        draw.text((3, py + 3), f"z={int(wz)}", fill=(255, 255, 255), font=font,
                  stroke_width=2, stroke_fill=(0, 0, 0))
    # World origin (spawn search starts here).
    cx, cy = to_px(0, 0)
    draw.line([(cx - 8 * s, cy), (cx + 8 * s, cy)], fill=(255, 255, 0), width=2)
    draw.line([(cx, cy - 8 * s), (cx, cy + 8 * s)], fill=(255, 255, 0), width=2)

    # Active volcanoes.
    for v in meta.get("volcanoes", []):
        if not v.get("active"):
            continue
        px, py = (v["x"] + 0.5) * s, (Y - v["y"] - 0.5) * s
        rr = 4 + s * 2
        draw.polygon([(px, py - rr), (px - rr, py + rr * 0.8), (px + rr, py + rr * 0.8)],
                     fill=(230, 60, 20), outline=(40, 0, 0))

    # Legend.
    land = rel > 0
    stats = (f"{X}x{Y} cells x {bs:g} nodes = {int(X * bs)}x{int(Y * bs)} nodes   "
             f"land {100 * land.mean():.0f}%   highest {int(dem.max())}   "
             f"deepest {int(dem.min())}   grid lines every {step} nodes   "
             f"yellow cross = 0,0   red = active volcanoes")
    if meta.get("wind_from") is not None:
        stats += f"   wind from {int(round(meta['wind_from']))} deg"
    if args.view != "relief":
        stats += f"   view: {args.view}"
    draw.rectangle([(0, im.height - 18 - 4 * s), (im.width, im.height)], fill=(0, 0, 0))
    draw.text((6, im.height - 15 - 4 * s), stats, fill=(255, 255, 255), font=font)
    return Image.alpha_composite(im, overlay).convert("RGB")


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("world", nargs="?", help="world folder (created if --seed is given)")
    ap.add_argument("--seed", help="map seed for a new world")
    ap.add_argument("--world", dest="world_opt", help="same as the positional world")
    ap.add_argument("-o", "--output", help="PNG to write (default: <world>/geoform_preview.png)")
    ap.add_argument("--scale", type=int, default=None, help="pixels per grid cell (default 2, or 1 with --fast)")
    ap.add_argument("--fast", action="store_true",
                    help="quick image: one pixel per grid cell and no crag detail (the world "
                         "and its grid are exactly the same; only the picture is coarser)")
    ap.add_argument("--plates", action="store_true", help="draw plate boundaries")
    ap.add_argument("--no-crags", action="store_true",
                    help="leave out the crags the mapgen adds on high ground (faster)")
    ap.add_argument("--view", choices=("relief", "climate", "rain", "heat"), default="relief",
                    help="relief (default), climate (rough biome colours), rain, or heat "
                         "(at ground level)")
    ap.add_argument("--chill", type=float, default=0.06,
                    help="heat lost per node above sea+20 for climate/heat views (default 0.06)")
    ap.add_argument("--exaggerate", type=float, default=4.0, help="hillshade relief exaggeration")
    ap.add_argument("--sea", type=float, default=1.0, help="sea level (water_level, default 1)")
    ap.add_argument("--regen", action="store_true", help="delete the world's grid and pregenerate again")
    ap.add_argument("--set", action="append", default=[], metavar="KEY=VALUE",
                    help="extra setting for pregeneration, e.g. geoform_plates=16")
    ap.add_argument("--config", help="Luanti config to take settings from (default: your minetest.conf)")
    ap.add_argument("--luanti", default="luanti", help="Luanti executable (default: luanti on PATH)")
    ap.add_argument("--game", default="minetest_game", help="game for new worlds (default minetest_game)")
    ap.add_argument("--no-link", action="store_true",
                    help="don't link the mod into a new world's worldmods (it is installed globally)")
    ap.add_argument("--timeout", type=int, default=600)
    args = ap.parse_args()
    if args.fast:
        args.no_crags = True
    if args.scale is None:
        args.scale = 1 if args.fast else 2

    world = args.world or args.world_opt
    if not world:
        if args.seed is None:
            ap.error("give a world folder, or --seed")
        world = tempfile.mkdtemp(prefix=f"trpreview_{args.seed}_")
    world = os.path.abspath(os.path.expanduser(world))
    if args.seed is not None and os.path.isfile(os.path.join(world_grid(world), "meta.json")) \
            and not args.regen:
        print("Note: this world already has a grid; --seed is ignored (use --regen).")

    grid_dir = world_grid(world)
    if args.regen and os.path.isdir(grid_dir):
        shutil.rmtree(grid_dir)
        snap = world_conf(world)
        if args.set and os.path.isfile(snap):
            os.unlink(snap)  # let new settings take effect
    if not os.path.isfile(os.path.join(grid_dir, "meta.json")):
        if not os.path.isfile(os.path.join(world, "world.mt")):
            if args.seed is None:
                sys.exit(f"{world} is not a world; give --seed to create one")
            new_world(world, args)
        pregenerate(world, args)

    maps, meta, wconf = load_grid(world)
    if "water_level" in read_conf(args.config or default_config()) and args.sea == 1.0:
        args.sea = float(read_conf(args.config or default_config())["water_level"])
    args.seed_offset = world_seed_offset(world, wconf)
    # (a world whose settings have crags but no crag_seeded yet gets false
    # the next time it starts, as init.lua decides)
    if str(wconf.get("crag_seeded", "true" if "crags" not in wconf else "false")).lower() == "false":
        args.seed_offset = 0  # early crag worlds: same layout in every world
    im = render(maps, meta, wconf, args)
    out = args.output or os.path.join(world, "geoform_preview.png")
    im.save(out)
    print(f"Wrote {out} ({im.width}x{im.height})")
    print(f"World: {world}")


if __name__ == "__main__":
    main()
