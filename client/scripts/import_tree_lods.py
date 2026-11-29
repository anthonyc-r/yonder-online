#!/usr/bin/env python3
"""Convert the three tree_LOD*.glb files to Yonder's compact YMS format."""

import argparse
import io
import json
import struct
from pathlib import Path

from PIL import Image, ImageFilter, ImageOps

from tree_billboard import render_billboard
from bark_geometry import sculpt_bark


COMPONENT = {
    5121: ("B", 1),
    5123: ("H", 2),
    5125: ("I", 4),
    5126: ("f", 4),
}
ELEMENTS = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}


def load_glb(path: Path):
    raw = path.read_bytes()
    magic, version, total = struct.unpack_from("<4sII", raw)
    if magic != b"glTF" or version != 2 or total != len(raw):
        raise ValueError(f"{path}: invalid GLB")
    offset = 12
    chunks = {}
    while offset < len(raw):
        size, kind = struct.unpack_from("<II", raw, offset)
        offset += 8
        chunks[kind] = raw[offset : offset + size]
        offset += size
    return json.loads(chunks[0x4E4F534A]), chunks[0x004E4942]


def accessor(doc, blob, index):
    acc = doc["accessors"][index]
    view = doc["bufferViews"][acc["bufferView"]]
    fmt, scalar_size = COMPONENT[acc["componentType"]]
    count = ELEMENTS[acc["type"]]
    item_size = scalar_size * count
    stride = view.get("byteStride", item_size)
    start = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
    unpack = struct.Struct("<" + fmt * count).unpack_from
    return [unpack(blob, start + i * stride) for i in range(acc["count"])]


def image_for_material(doc, blob, material_index):
    material = doc["materials"][material_index]
    texture_index = material["pbrMetallicRoughness"]["baseColorTexture"]["index"]
    image_index = doc["textures"][texture_index]["source"]
    image = doc["images"][image_index]
    view = doc["bufferViews"][image["bufferView"]]
    start = view.get("byteOffset", 0)
    return Image.open(io.BytesIO(blob[start : start + view["byteLength"]])).convert("RGBA")


def image_for_texture(doc, blob, texture_index):
    image_index = doc["textures"][texture_index]["source"]
    image = doc["images"][image_index]
    view = doc["bufferViews"][image["bufferView"]]
    start = view.get("byteOffset", 0)
    return Image.open(io.BytesIO(blob[start : start + view["byteLength"]])).convert("RGBA")


def convert(src: Path, dst: Path, target_height: float, embed_texture: bool, billboard: bool = False, gnarled: bool = False):
    doc, blob = load_glb(src)
    materials = {m.get("name", ""): i for i, m in enumerate(doc["materials"])}
    bark = image_for_material(doc, blob, materials["branches"])
    leaves = image_for_material(doc, blob, materials["leaves"])
    side = max(bark.width, bark.height, leaves.width, leaves.height)
    bark = bark.resize((side, side), Image.Resampling.LANCZOS)
    leaves = leaves.resize((side, side), Image.Resampling.LANCZOS)
    atlas = Image.new("RGBA", (side * 2, side))
    atlas.paste(bark, (0, 0))
    atlas.paste(leaves, (side, 0))
    bark_height = ImageOps.autocontrast(bark.convert("L").filter(ImageFilter.GaussianBlur(1.2)), cutoff=2)
    if embed_texture:
        branch_material = doc["materials"][materials["branches"]]
        normal = image_for_texture(doc, blob, branch_material["normalTexture"]["index"])
        normal = normal.resize((side, side), Image.Resampling.LANCZOS)
        # A bounded artistic height estimate: dark cracks recede, bright bark rises.
        # Keep the authored RGB normals; pack height in their unused alpha channel.
        normal.putalpha(bark_height)
        normal_atlas = Image.new("RGBA", (side * 2, side), (128, 128, 255, 255))
        normal_atlas.paste(normal, (0, 0))
        normal_atlas.save(dst.parent / "pine_normal.png", optimize=True)

    primitives = []
    ymax = 0.0
    for mesh in doc["meshes"]:
        for primitive in mesh["primitives"]:
            attrs = primitive["attributes"]
            positions = accessor(doc, blob, attrs["POSITION"])
            ymax = max(ymax, max(p[1] for p in positions))
            primitives.append(
                (
                    positions,
                    accessor(doc, blob, attrs["NORMAL"]),
                    accessor(doc, blob, attrs["TEXCOORD_0"]),
                    accessor(doc, blob, primitive["indices"]),
                    primitive.get("material", 0),
                )
            )
    scale = target_height / ymax
    vertices = []
    indices = []
    for positions, normals, uvs, primitive_indices, material_index in primitives:
        base = len(vertices)
        is_leaves = doc["materials"][material_index].get("name") == "leaves"
        u_offset = 0.5 if is_leaves else 0.0
        primitive_vertices = []
        for p, n, uv in zip(positions, normals, uvs):
            primitive_vertices.append(
                (
                    p[0] * scale,
                    p[1] * scale,
                    p[2] * scale,
                    n[0],
                    n[1],
                    n[2],
                    u_offset + uv[0] * 0.5,
                    uv[1],
                )
            )
        local_indices = [i[0] for i in primitive_indices]
        if gnarled and not is_leaves:
            primitive_vertices, local_indices = sculpt_bark(primitive_vertices, local_indices, bark_height, embed_texture)
        vertices.extend(primitive_vertices)
        indices.extend(base + i for i in local_indices)

    texture = b""
    if embed_texture:
        encoded = io.BytesIO()
        atlas.save(encoded, format="PNG", optimize=True)
        texture = encoded.getvalue()
    with dst.open("wb") as out:
        out.write(struct.pack("<4s6I", b"YMS1", 0, len(vertices), len(indices), 0, 0, len(texture)))
        for vertex in vertices:
            out.write(struct.pack("<8f4B4f", *vertex, 0, 0, 0, 0, 0.0, 0.0, 0.0, 0.0))
        out.write(struct.pack(f"<{len(indices)}I", *indices))
        out.write(texture)
    if billboard:
        # Match WorldView's camera-facing card bounds, without baked lighting.
        radius = max(abs(v[axis]) for v in vertices for axis in (0, 2))
        (dst.parent / "pine-card.png").write_bytes(
            render_billboard(vertices, indices, atlas.width, atlas.height, atlas.tobytes(), half_extent=radius)
        )
    print(f"{src.name} -> {dst.name}: {len(vertices)} vertices, {len(indices) // 3} triangles")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--height", type=float, default=15.0)
    parser.add_argument("--billboard", action="store_true", help="Rebake the distant card from LOD0")
    parser.add_argument("--gnarled-trunks", action="store_true", help="Displace near bark while preserving the authored trunk profile")
    args = parser.parse_args()
    args.destination.mkdir(parents=True, exist_ok=True)
    for lod in range(3):
        convert(
            args.source / f"tree_LOD{lod}.glb",
            args.destination / f"pine_lod{lod}.yms",
            args.height,
            lod == 0,
            args.billboard and lod == 0,
            args.gnarled_trunks,
        )


if __name__ == "__main__":
    main()
