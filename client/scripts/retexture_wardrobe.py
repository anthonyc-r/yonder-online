#!/usr/bin/env python3
"""Round-trip a complete fitted outfit through Meshy texturing without refitting.

Export combines ten static fitting surfaces into one primitive and assigns each
unchanged slot UV a tile in a 4x4 atlas. Import accepts only the original UV
mapping, crops generated maps, and changes texture bytes only in the YMS files.
Paid API requests are deliberately outside this local conversion utility.
"""
import argparse
import hashlib
import io
import json
import struct
from pathlib import Path

import numpy as np
from PIL import Image

from import_item_models import accessor
from import_player_avatar import image_bytes, png
from optimize_model_textures import read_glb
from wearable_assets import read, SLOTS

FAMILIES = ['linen', 'padded', 'leather', 'mail', 'plate']
DESIGN_MATERIALS = dict(linen='linen', padded='quilt', leather='leather', mail='mail', plate='plate')
RETAIN_HEAD = {'linen','padded','plate'}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def surface_hash(mesh):
    v = mesh['vertices']
    return sha(b''.join(v[name].tobytes() for name in ['p','n','uv'])+mesh['indices'].tobytes())


def save_material_references(args):
    """Keep authored cloth identity, sallet rivets and categorical metal masks."""
    first = 242+10*FAMILIES.index(args.family)
    if args.family in RETAIN_HEAD:
        for kind in ['albedo','normal','orm']:
            (args.output/f'{args.family}-head-{kind}.png').write_bytes(
                (args.assets/f'worn_{first}_{kind}.png').read_bytes())
    if args.family=='mail':
        for slot in range(10):
            source = Image.open(args.assets/f'worn_{first+slot}_orm.png').convert('RGB')
            source.getchannel('B').save(args.output/f'mail-metallic-{slot}.png')
        for slot in [6,7]:
            for kind in ['albedo','normal','orm']:
                (args.output/f'mail-leg-{slot}-{kind}.png').write_bytes(
                    (args.assets/f'worn_{first+slot}_{kind}.png').read_bytes())


def export(args):
    args.output.mkdir(parents=True, exist_ok=True)
    save_material_references(args)
    first = 242+10*FAMILIES.index(args.family)
    positions, normals, uvs, indices, entries = [], [], [], [], []
    count = 0
    for slot, name in enumerate(SLOTS):
        type_id = first+slot
        path = args.assets/f'worn_{type_id}.yms'
        design = json.loads(path.with_suffix('.json').read_text())['design']
        if design['material']!=DESIGN_MATERIALS[args.family]:
            raise ValueError(f'{path}: requested {args.family} does not match design material {design["material"]}')
        mesh = read(path)
        v = mesh['vertices']
        if v['uv'].min() < -1e-6 or v['uv'].max() > 1+1e-6:
            raise ValueError(f'{path}: slot UVs leave the unit square')
        uv = (v['uv']+np.array([slot % 4, slot//4]))/4
        joined = np.c_[v['p'], v['n'], uv].astype('<f4')
        unique, remap = np.unique(joined, axis=0, return_inverse=True)
        positions.append(unique[:, :3]);normals.append(unique[:, 3:6]);uvs.append(unique[:, 6:])
        indices.append(remap[mesh['indices']]+count)
        count += len(unique)
        entries.append(dict(type=type_id, slot=name, tile=[slot % 4, slot//4],
                            source_sha256=sha(path.read_bytes()),
                            surface_sha256=surface_hash(mesh),
                            geometry_sha256=sha(v.tobytes()+mesh['indices'].tobytes())))
    doc = dict(asset=dict(version='2.0', generator='Yonder fixed-slot texture atlas'),
               scene=0, scenes=[dict(nodes=[0])], nodes=[dict(mesh=0, name=args.family+' outfit')],
               meshes=[], materials=[dict(name=args.family, doubleSided=True,
                   pbrMetallicRoughness=dict(baseColorFactor=[.7, .7, .7, 1], metallicFactor=0, roughnessFactor=.8))],
               buffers=[], bufferViews=[], accessors=[])
    blob = bytearray()
    def attribute(values, kind, component=5126):
        data = np.asarray(values, dtype={5123:'<u2', 5125:'<u4', 5126:'<f4'}[component])
        blob.extend(b'\0'*(-len(blob)%4))
        view = len(doc['bufferViews'])
        doc['bufferViews'].append(dict(buffer=0, byteOffset=len(blob), byteLength=data.nbytes))
        blob.extend(data.tobytes())
        item = dict(bufferView=view, componentType=component, count=len(data), type=kind)
        if kind=='VEC3':
            item.update(min=data.min(axis=0).tolist(), max=data.max(axis=0).tolist())
        doc['accessors'].append(item)
        return len(doc['accessors'])-1
    attrs = dict(POSITION=attribute(np.concatenate(positions), 'VEC3'),
                 NORMAL=attribute(np.concatenate(normals), 'VEC3'),
                 TEXCOORD_0=attribute(np.concatenate(uvs), 'VEC2'))
    idx = attribute(np.concatenate(indices).ravel(), 'SCALAR', 5123 if count<65536 else 5125)
    doc['meshes'].append(dict(primitives=[dict(attributes=attrs, indices=idx, material=0)]))
    doc['buffers'].append(dict(byteLength=len(blob)))
    encoded = json.dumps(doc, separators=(',', ':')).encode()
    encoded += b' '*(-len(encoded)%4)
    blob.extend(b'\0'*(-len(blob)%4))
    data = (struct.pack('<4sII', b'glTF', 2, 28+len(encoded)+len(blob)) +
            struct.pack('<II', len(encoded), 0x4E4F534A)+encoded+
            struct.pack('<II', len(blob), 0x004E4942)+blob)
    destination = args.output/(args.family+'-input.glb')
    destination.write_bytes(data)
    manifest = dict(family=args.family, atlas_grid=4, source=str(args.assets.resolve()),
                    input_glb_sha256=sha(data), vertices=count,
                    triangles=sum(len(i) for i in indices), slots=entries)
    (args.output/(args.family+'-atlas.json')).write_text(json.dumps(manifest, indent=2)+'\n')
    print(json.dumps(dict(path=str(destination), bytes=len(data), **manifest), indent=2))


def replace_embedded(path, texture):
    data = bytearray(path.read_bytes())
    old_length = struct.unpack_from('<I', data, 24)[0]
    before = bytes(data[:-old_length]) if old_length else bytes(data)
    struct.pack_into('<I', data, 24, len(texture))
    result = bytes(data[:-old_length])+texture if old_length else bytes(data)+texture
    # Apart from the texture byte count and appended texture, preserve every
    # geometry/animation byte, including flags and the dropped orientation.
    assert result[:24] == before[:24] and result[28:len(before)] == before[28:]
    path.write_bytes(result)


def mail_steel_midtones(image, mask):
    """A metal albedo is reflectance, not a diffuse photograph of dark mail.

    Preserve generated ring contrast while calibrating authored steel regions
    to a satin midtone. Leather remains untouched; slight warm oxidation stays
    in the steel without turning generated brown gloves into brass.
    """
    colour = np.asarray(image.convert('RGB'), dtype=float)
    weight = np.asarray(mask.resize(image.size, Image.Resampling.LANCZOS), dtype=float)/255
    luminance = colour @ np.array([.2126,.7152,.0722])
    median = float(np.median(luminance[weight>.8]))
    if median < 100:
        steel = luminance[:, :, None]*np.array([.98, 1., 1.025])*.8+colour*.2
        steel *= 160/max(1, median)
        colour = colour*(1-weight[:, :, None])+np.clip(steel, 0, 235)*weight[:, :, None]
    return Image.fromarray(np.round(np.clip(colour, 0, 255)).astype('uint8'))


def assert_original_slot_layout(mesh, original, blob, primitive, entry):
    """Allow reviewed normal refinements only when every textured triangle matches."""
    positions=accessor(original,blob,primitive['attributes']['POSITION'])
    uvs=accessor(original,blob,primitive['attributes']['TEXCOORD_0'])
    faces=accessor(original,blob,primitive['indices']).reshape(-1,3)
    tile=np.asarray(entry['tile']);centres=np.floor(uvs[faces].mean(axis=1)*4).astype(int)
    source_faces=faces[np.all(centres==tile,axis=1)]
    v=mesh['vertices'];actual=mesh['indices']
    if actual.shape!=source_faces.shape:raise ValueError('Archived slot topology changed')
    if not np.allclose(v['p'][actual],positions[source_faces],atol=1e-6,rtol=0):raise ValueError('Archived slot positions changed')
    expected_uv=uvs[source_faces]*4-tile
    if not np.allclose(v['uv'][actual],expected_uv,atol=1e-6,rtol=0):raise ValueError('Archived slot UV layout changed')


def import_maps(args):
    atlas = json.loads((args.output/(args.family+'-atlas.json')).read_text())
    first = 242+10*FAMILIES.index(args.family)
    skipped=set(getattr(args,'skip_types',[]) or [])
    if not skipped<=set(range(242,292)):raise ValueError('Invalid skipped wearable ID')
    selected=[entry for entry in atlas['slots'] if entry['type'] not in skipped]
    if [e['type'] for e in atlas['slots']]!=list(range(first,first+10)):
        raise ValueError('Atlas family does not match the canonical item IDs')
    _, original, source_blob = read_glb(args.output/(args.family+'-input.glb'))
    _, doc, blob = read_glb(args.result)
    if len(doc['meshes'])!=1 or len(doc['meshes'][0]['primitives'])!=1:
        raise ValueError('Generated atlas must have a single texture material')
    src = original['meshes'][0]['primitives'][0]
    dst = doc['meshes'][0]['primitives'][0]
    # Meshy recentres/scales its temporary mesh and cleans sub-millimetre
    # slivers. Check UV correspondence in normalized geometry, then discard
    # that geometry completely. Repacking UVs must never paint the wrong slot.
    def mapping(d, b, primitive):
        p = accessor(d, b, primitive['attributes']['POSITION']).astype(float)
        uv = accessor(d, b, primitive['attributes']['TEXCOORD_0']).astype(float)
        p = (p-(p.min(axis=0)+p.max(axis=0))/2)/np.ptp(p, axis=0).max()
        return np.c_[p, uv]
    before, after = mapping(original, source_blob, src), mapping(doc, blob, dst)
    def nearest(a, b):
        return np.concatenate([np.sqrt(((a[o:o+128, None]-b[None])**2).sum(axis=2).min(axis=1))
                               for o in range(0, len(a), 128)])
    generated_error = nearest(after, before)
    if generated_error.max()>1e-4:
        raise ValueError('Meshy changed geometry/UV correspondence; cannot crop safely')
    source_error = nearest(before, after)
    p = accessor(original, source_blob, src['attributes']['POSITION']).astype(float)
    faces = accessor(original, source_blob, src['indices']).reshape(-1, 3)
    absent_faces = (source_error[faces]>1e-4).any(axis=1)
    areas = np.linalg.norm(np.cross(p[faces[:,1]]-p[faces[:,0]], p[faces[:,2]]-p[faces[:,0]]), axis=1)/2
    missing_area = float(areas[absent_faces].sum())
    if missing_area>1e-5:
        raise ValueError('Generated texture loses meaningful source surface coverage')
    correspondence = dict(maximum_normalized_position_uv_error=float(generated_error.max()),
                          cleaned_sliver_area_square_metres=missing_area,
                          runtime_geometry='unchanged')
    material = doc['materials'][dst['material']]
    pbr = material['pbrMetallicRoughness']
    images = dict(albedo=Image.open(io.BytesIO(image_bytes(doc, blob, pbr['baseColorTexture']))).convert('RGB'),
                  normal=Image.open(io.BytesIO(image_bytes(doc, blob, material['normalTexture']))).convert('RGB'),
                  orm=Image.open(io.BytesIO(image_bytes(doc, blob, pbr['metallicRoughnessTexture']))).convert('RGB'))
    if 'occlusionTexture' in material:
        occlusion = Image.open(io.BytesIO(image_bytes(doc, blob, material['occlusionTexture']))).convert('RGB')
        occlusion = occlusion.resize(images['orm'].size, Image.Resampling.LANCZOS)
        rgb = np.array(images['orm']);rgb[:, :, 0] = np.array(occlusion)[:, :, 0]
    else:
        rgb = np.array(images['orm']);rgb[:, :, 0] = 255
    images['orm'] = Image.fromarray(rgb)
    # Complete validation before touching any member of the outfit.
    for entry in selected:
        path = args.assets/f"worn_{entry['type']}.yms"
        if json.loads(path.with_suffix('.json').read_text())['design']['material']!=DESIGN_MATERIALS[args.family]:
            raise ValueError('Atlas family does not match the authored design material')
        mesh = read(path)
        current = surface_hash(mesh) if 'surface_sha256' in entry else sha(mesh['vertices'].tobytes()+mesh['indices'].tobytes())
        if current!=entry.get('surface_sha256', entry['geometry_sha256']):
            if not getattr(args,'allow_normal_refinement',False):raise ValueError(f'{path}: fitting geometry changed while texturing')
            assert_original_slot_layout(mesh,original,source_blob,src,entry)
    for kind, im in images.items():
        if min(im.size)<4 or im.width % 4 or im.height % 4:
            raise ValueError(f'{kind}: generated image cannot be divided into four equal tiles')
    for entry in selected:
        type_id = entry['type'];col, row = entry['tile']
        path = args.assets/f'worn_{type_id}.yms'
        for kind, im in images.items():
            w, h = im.size
            crop = im.crop((col*w//4, row*h//4, (col+1)*w//4, (row+1)*h//4))
            maximum = 1024 if entry['slot']=='torso' and kind=='albedo' else 512
            crop.thumbnail((maximum, maximum), Image.Resampling.LANCZOS)
            if kind=='normal':
                pixels = np.array(crop);pixels[:, :, 1] = 255-pixels[:, :, 1];crop = Image.fromarray(pixels)
            if args.family=='mail' and type_id<276 and kind=='albedo':
                crop = mail_steel_midtones(crop, Image.open(args.output/f'mail-metallic-{type_id-272}.png').convert('L'))
            if args.family=='mail' and type_id<276 and kind=='orm':
                # Generated mail was misclassified as cloth. The authored
                # categorical mask knows which rings/hardware are metal.
                mask = Image.open(args.output/f'mail-metallic-{type_id-272}.png').convert('L')
                pixels = np.array(crop);pixels[:, :, 2] = np.array(mask.resize(crop.size, Image.Resampling.LANCZOS))
                crop = Image.fromarray(pixels)
            encoded = png(crop)
            if entry['slot']=='head' and args.family in RETAIN_HEAD:
                encoded = (args.output/f'{args.family}-head-{kind}.png').read_bytes()
            if args.family=='mail' and type_id in [278,279]:
                encoded = (args.output/f'mail-leg-{type_id-272}-{kind}.png').read_bytes()
            (args.assets/f'worn_{type_id}_{kind}.png').write_bytes(encoded)
            if kind=='albedo':
                replace_embedded(path, encoded)
                replace_embedded(args.assets/f'dropped_{type_id}.yms', encoded)
        manifest_path = path.with_suffix('.json')
        report = json.loads(manifest_path.read_text())
        for name in report['artifacts']:
            report['artifacts'][name] = sha((args.assets/name).read_bytes())
        report.update(sha256=sha(path.read_bytes()), texture_source=dict(method='meshy_fixed_uv_atlas',
                      task_id=args.task_id, family=args.family, source_glb_sha256=atlas['input_glb_sha256'],
                      output_glb_sha256=sha(args.result.read_bytes()), correspondence=correspondence,
                      retained_authored_head=entry['slot']=='head' and args.family in RETAIN_HEAD,
                      retained_authored_metallic=args.family=='mail' and type_id<276,
                      retained_authored_ring_legs=type_id in [278,279],
                      steel_albedo_calibrated=args.family=='mail' and type_id<276), visual_review='pending')
        manifest_path.write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps(dict(family=args.family, imported=len(selected), skipped=sorted(skipped), task_id=args.task_id), indent=2))


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('operation', choices=['export','import'])
    parser.add_argument('--assets', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--family', choices=FAMILIES, required=True)
    parser.add_argument('--result', type=Path)
    parser.add_argument('--task-id')
    parser.add_argument('--skip-types',nargs='*',type=int,default=[],help='Keep newer separately authored slots when restoring archived atlases')
    parser.add_argument('--allow-normal-refinement',action='store_true',help='Accept changed normals only after exact textured-triangle position/UV verification')
    args = parser.parse_args()
    if args.operation=='export':export(args)
    else:
        if not args.result or not args.task_id:parser.error('Import requires --result and --task-id')
        import_maps(args)
