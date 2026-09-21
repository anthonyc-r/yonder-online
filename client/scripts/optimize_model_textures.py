#!/usr/bin/env python3
"""Create texture-optimized GLBs without changing meshes, rigs or animations.

Requires Pillow and NumPy. Originals are never overwritten. Example:
  python optimize_model_textures.py '/path/Models' '/path/Models Optimized'
"""

import argparse
import copy
import hashlib
import io
import json
import struct
from pathlib import Path

import numpy as np
from PIL import Image

LARGE = {
    'campfire', 'furnace', 'brick oven', 'wooden roof', 'stone roof',
    'wolf carcass', 'dog carcass', 'bear carcass', 'horse carcass',
    'settlement token', 'market stall', 'mint', 'guard', 'guard corpse', 'settlement trader',
    'animal_feeder', 'animal feeder',
    'bear animated', 'horse animated', 'dog animated', 'wolf animated',
    'animal pelt', 'barrel', 'bed', 'bench', 'building plan', 'chair', 'chest',
    'cupboard', 'deer', 'deer carcass', 'felled pine', 'large anvil', 'metal gate', 'pelt rug',
    'rabbit', 'rabbit carcass', 'rock fence', 'shelf', 'stone doorway',
    'stone fence', 'stone wall', 'stone window', 'stool', 'table',
    'tall stone wall', 'timber wall', 'wooden door', 'wooden doorway', 'wooden fence',
    'wooden gate', 'wooden window',
}


def read_glb(path):
    raw = path.read_bytes()
    if len(raw) < 12 or struct.unpack_from('<4sII', raw) != (b'glTF', 2, len(raw)):
        raise ValueError(f'{path}: invalid GLB header')
    chunks = []
    pos = 12
    while pos < len(raw):
        size, kind = struct.unpack_from('<II', raw, pos)
        pos += 8
        if size % 4 or pos + size > len(raw):
            raise ValueError(f'{path}: invalid chunk')
        chunks.append((kind, raw[pos:pos + size]))
        pos += size
    if [kind for kind, _ in chunks] != [0x4E4F534A, 0x004E4942]:
        raise ValueError(f'{path}: expected JSON and BIN chunks only')
    doc = json.loads(chunks[0][1])
    if len(doc.get('buffers', [])) != 1 or 'uri' in doc['buffers'][0]:
        raise ValueError(f'{path}: expected one embedded buffer')
    return raw, doc, chunks[1][1]


def view_bytes(doc, blob, index):
    view = doc['bufferViews'][index]
    start = view.get('byteOffset', 0)
    if view.get('buffer', 0) != 0 or start + view['byteLength'] > len(blob):
        raise ValueError('Invalid buffer view')
    return blob[start:start + view['byteLength']]


def image_roles(doc):
    roles = {i: set() for i in range(len(doc.get('images', [])))}

    def walk(value):
        if isinstance(value, dict):
            for key, child in value.items():
                if key.endswith('Texture') and isinstance(child, dict) and 'index' in child:
                    tex = doc['textures'][child['index']]
                    if 'source' not in tex:
                        raise ValueError('Unsupported texture source extension')
                    role = ('normal' if 'normal' in key.lower() else
                            'color' if key in ('baseColorTexture', 'emissiveTexture',
                                              'specularColorTexture', 'sheenColorTexture') else 'data')
                    roles[tex['source']].add(role)
                walk(child)
        elif isinstance(value, list):
            for child in value:
                walk(child)

    walk(doc.get('materials', []))
    return roles


def resize_texture(raw, roles, limit):
    with Image.open(io.BytesIO(raw)) as image:
        image.load()
        original_size = image.size
        if image.mode not in ('RGB', 'RGBA') or len(roles) > 1:
            raise ValueError(f'Unsupported image mode or mixed roles: {image.mode}, {roles}')
        ratio = min(1, limit / max(image.size))
        size = tuple(max(1, round(d * ratio)) for d in image.size)
        pixels = np.asarray(image, dtype=np.float32) / 255
    rgb = pixels[:, :, :3]
    role = next(iter(roles), 'data')
    if role == 'color':
        rgb = np.where(rgb <= 0.04045, rgb / 12.92, ((rgb + 0.055) / 1.055) ** 2.4)
    elif role == 'normal':
        rgb = rgb * 2 - 1
    alpha = pixels[:, :, 3:4] if pixels.shape[2] == 4 else None
    if alpha is not None and role == 'color':
        rgb = rgb * alpha

    def resample(array):
        return np.stack([np.asarray(Image.fromarray(array[:, :, c]).resize(
            size, Image.Resampling.LANCZOS)) for c in range(array.shape[2])], axis=2)

    rgb = resample(rgb)
    if alpha is not None:
        alpha = np.clip(resample(alpha), 0, 1)
        if role == 'color':
            rgb = rgb / np.maximum(alpha, 1e-8)
    if role == 'normal':
        length = np.linalg.norm(rgb, axis=2, keepdims=True)
        rgb = np.where(length > 1e-8, rgb / np.maximum(length, 1e-8), [0, 0, 1])
        rgb = rgb * 0.5 + 0.5
    elif role == 'color':
        rgb = np.clip(rgb, 0, 1)
        rgb = np.where(rgb <= 0.0031308, rgb * 12.92, 1.055 * rgb ** (1 / 2.4) - 0.055)
    result = rgb if alpha is None else np.concatenate((rgb, alpha), axis=2)
    result = Image.fromarray(np.uint8(np.round(np.clip(result, 0, 1) * 255)))
    encoded = io.BytesIO()
    # Keep data channels and transparency lossless after resampling.
    jpeg = role == 'color' and alpha is None
    result.save(encoded, format='JPEG' if jpeg else 'PNG',
                **({'quality': 85, 'subsampling': 0, 'optimize': True} if jpeg else {'optimize': True}))
    return encoded.getvalue(), 'image/jpeg' if jpeg else 'image/png', original_size, size


def optimize(source, destination, texture_limit=None):
    raw, original, blob = read_glb(source)
    doc = copy.deepcopy(original)
    replacements = {}
    records = []
    name = source.stem.lower().replace('_', ' ')
    limit = (2048 if name in {'watchtower','caravel','carrack','galleon'} else
             1024 if name in LARGE or name in {'rowboat','small sailing boat'} or name.endswith(' frame') else 512)
    if texture_limit is not None: limit = texture_limit
    roles = image_roles(doc)
    for i, image in enumerate(doc.get('images', [])):
        if 'bufferView' not in image:
            raise ValueError(f'{source}: external image is unsupported')
        index = image['bufferView']
        if index in replacements:
            raise ValueError('Shared image buffer view is unsupported')
        data = view_bytes(original, blob, index)
        converted, mime, before, after = resize_texture(data, roles[i], limit)
        replacements[index] = converted
        image['mimeType'] = mime
        records.append(dict(index=i, roles=sorted(roles[i]), before=before, after=after,
                            original_bytes=len(data), optimized_bytes=len(converted)))

    # Replace image ranges in place, preserving every other byte and shifting
    # subsequent offsets by a multiple of four (including any unreferenced data).
    output = bytearray()
    cursor = 0
    shifts = []
    for index in sorted(replacements, key=lambda n: original['bufferViews'][n].get('byteOffset', 0)):
        view = original['bufferViews'][index]
        start, end = view.get('byteOffset', 0), view.get('byteOffset', 0) + view['byteLength']
        if start < cursor:
            raise ValueError('Overlapping image ranges')
        for other_index, other in enumerate(original['bufferViews']):
            other_start = other.get('byteOffset', 0)
            if other_index != index and other_start < end and other_start + other['byteLength'] > start:
                raise ValueError('Image overlaps another buffer view')
        output.extend(blob[cursor:start])
        data = replacements[index]
        output.extend(data)
        padding = (view['byteLength'] - len(data)) % 4
        output.extend(b'\0' * padding)
        shifts.append((end, len(data) + padding - view['byteLength']))
        doc['bufferViews'][index]['byteLength'] = len(data)
        cursor = end
    output.extend(blob[cursor:original['buffers'][0]['byteLength']])
    for view in doc.get('bufferViews', []):
        old_offset = view.get('byteOffset', 0)
        view['byteOffset'] = old_offset + sum(delta for end, delta in shifts if end <= old_offset)
    doc['buffers'][0]['byteLength'] = len(output)
    encoded_json = json.dumps(doc, separators=(',', ':')).encode()
    encoded_json += b' ' * (-len(encoded_json) % 4)
    output.extend(b'\0' * (-len(output) % 4))
    encoded = (struct.pack('<4sII', b'glTF', 2, 28 + len(encoded_json) + len(output)) +
               struct.pack('<II', len(encoded_json), 0x4E4F534A) + encoded_json +
               struct.pack('<II', len(output), 0x004E4942) + output)
    if not records:
        encoded = raw
    with destination.open('xb') as file:
        file.write(encoded)
    _, checked, checked_blob = read_glb(destination)
    for index in range(len(original.get('bufferViews', []))):
        expected = replacements.get(index, view_bytes(original, blob, index))
        if view_bytes(checked, checked_blob, index) != expected:
            raise ValueError(f'{source}: buffer view {index} changed unexpectedly')
    for key in original:
        if key not in ('buffers', 'bufferViews', 'images') and checked[key] != original[key]:
            raise ValueError(f'{source}: {key} changed unexpectedly')
    for image in checked.get('images', []):
        with Image.open(io.BytesIO(view_bytes(checked, checked_blob, image['bufferView']))) as decoded:
            decoded.load()
            if max(decoded.size) > limit:
                raise ValueError('Texture exceeds requested size')
    if source.read_bytes() != raw:
        raise ValueError('Source changed during optimization')
    return dict(name=source.name, source_sha256=hashlib.sha256(raw).hexdigest(),
                output_sha256=hashlib.sha256(encoded).hexdigest(), original_bytes=len(raw),
                optimized_bytes=len(encoded), texture_limit=limit, images=records,
                animations=len(original.get('animations', [])), validated=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('destination', type=Path)
    args = parser.parse_args()
    sources = sorted(args.source.glob('*.glb'))
    if not sources or args.destination.exists():
        parser.error('Source must contain GLBs; destination must be a new directory')
    args.destination.mkdir(parents=True)
    results = []
    for source in sources:
        row = optimize(source, args.destination / source.name)
        results.append(row)
        print(f"{source.name}: {row['original_bytes']:,} -> {row['optimized_bytes']:,} bytes", flush=True)
    summary = dict(models=len(results), original_bytes=sum(r['original_bytes'] for r in results),
                   optimized_bytes=sum(r['optimized_bytes'] for r in results), models_detail=results)
    (args.destination / 'optimization-manifest.json').write_text(json.dumps(summary, indent=2) + '\n')
    print(json.dumps({k: v for k, v in summary.items() if k != 'models_detail'}))


if __name__ == '__main__':
    main()
