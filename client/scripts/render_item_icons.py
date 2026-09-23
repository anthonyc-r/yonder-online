#!/usr/bin/env python3
"""Render shipped YMS models as 64px transparent inventory icons with Blender.

blender --background --factory-startup --python client/scripts/render_item_icons.py --
Reads the imported-model manifest; use --only KEY to refresh a single icon.
No original GLBs are needed. Uses the first animation pose for skinned models.
"""
import argparse
import json
import math
import struct
import sys
import tempfile
from pathlib import Path

import bpy
import numpy as np
from mathutils import Matrix, Quaternion, Vector

ROOT = Path(__file__).resolve().parents[1]
LEGACY_MODELS = [
    dict(key='crude_knife', type=7, mesh='crude-knife.yms', shape='tool'),
    dict(key='wooden_wall', type=5, mesh='wooden-fence.yms', shape='wall'),
]


def transform(values):
    p, q, s = values[:3], values[3:7], values[7:10]
    return Matrix.LocRotScale(Vector(p), Quaternion((q[3], *q[:3])), Vector(s))


def read_yms(path):
    data = path.read_bytes()
    magic, flags, nv, ni, nb, na, texture_bytes = struct.unpack_from('<4s6I', data)
    if magic != b'YMS1' or flags & ~3:
        raise ValueError(f'Unsupported mesh: {path}')
    dtype = np.dtype([('p', '<f4', 3), ('n', '<f4', 3), ('uv', '<f4', 2),
                      ('j', 'u1', 4), ('w', '<f4', 4)])
    verts = np.frombuffer(data, dtype=dtype, count=nv, offset=28)
    indices = np.frombuffer(data, dtype='<u4', count=ni, offset=28+nv*52).reshape(-1, 3)
    offset = 28+nv*52+ni*4
    bones = []; parents=[]
    for _ in range(nb):
        bone = struct.unpack_from('<32shH10f', data, offset)
        parents.append(bone[1]); bones.append(bone[3:]); offset += 76
    pose = {}
    for animation in range(na):
        _, _, tracks = struct.unpack_from('<32sfI', data, offset); offset += 40
        for _ in range(tracks):
            bone, _, keys = struct.unpack_from('<HHI', data, offset); offset += 8
            if animation == 0 and keys:
                pose[bone] = struct.unpack_from('<11f', data, offset)[1:]
            offset += keys*44
    if offset+texture_bytes != len(data):
        raise ValueError(f'Invalid YMS size: {path}')
    positions = verts['p'].astype(float)
    normals = verts['n'].astype(float)
    if pose:
        posed = np.zeros_like(positions); posed_normals = np.zeros_like(normals)
        bind_world={};pose_world={}
        def world(index,posed,visiting=None):
            cache=pose_world if posed else bind_world
            if index in cache:return cache[index]
            visiting=set() if visiting is None else visiting
            if index in visiting:raise ValueError('Cyclic skeleton')
            visiting.add(index);base=bones[index]
            delta=pose.get(index,(0,0,0,0,0,0,1,1,1,1)) if posed else (0,0,0,0,0,0,1,1,1,1)
            q=Quaternion((base[6],*base[3:6])) @ Quaternion((delta[6],*delta[3:6]))
            local=Matrix.LocRotScale(Vector(base[:3])+Vector(delta[:3]),q,Vector([base[7+i]*delta[7+i] for i in range(3)]))
            parent=parents[index]
            if parent < -1 or parent>=len(bones):raise ValueError('Invalid skeleton parent')
            cache[index]=(world(parent,posed,visiting) @ local) if parent>=0 else local
            visiting.remove(index);return cache[index]
        for index, base in enumerate(bones):
            delta = pose.get(index, (0,0,0, 0,0,0,1, 1,1,1))
            base_q = Quaternion((base[6], *base[3:6]))
            delta_q = Quaternion((delta[6], *delta[3:6]))
            current = Matrix.LocRotScale(Vector(base[:3])+Vector(delta[:3]), base_q @ delta_q,
                                        Vector([base[7+i]*delta[7+i] for i in range(3)]))
            matrix = np.array(world(index,True) @ world(index,False).inverted())
            weights = ((verts['j'] == index)*verts['w']).sum(axis=1)[:, None]
            posed += (np.c_[positions, np.ones(nv)] @ matrix.T)[:, :3]*weights
            posed_normals += (normals @ np.linalg.inv(matrix[:3,:3]))*weights
        positions, normals = posed, posed_normals
    # Game Y-up to Blender Z-up, preserving handedness.
    positions = positions[:, [0,2,1]]*np.array([1,-1,1])
    normals = normals[:, [0,2,1]]*np.array([1,-1,1])
    normals /= np.maximum(np.linalg.norm(normals, axis=1)[:,None], 1e-12)
    positions -= (positions.min(axis=0)+positions.max(axis=0))/2
    positions *= 2/max(np.ptp(positions, axis=0))
    return positions, normals, verts['uv'], indices, data[offset:]


def material(row, assets, colour_path):
    mat = bpy.data.materials.new('IconMaterial'); mat.use_nodes = True
    nodes, links = mat.node_tree.nodes, mat.node_tree.links
    shader = nodes.get('Principled BSDF')
    def image_node(path, data=False):
        node = nodes.new('ShaderNodeTexImage'); node.image = bpy.data.images.load(str(path), check_existing=False)
        node.extension = 'EXTEND'
        if data: node.image.colorspace_settings.name = 'Non-Color'
        return node
    colour = image_node(colour_path)
    links.new(colour.outputs['Color'], shader.inputs['Base Color'])
    links.new(colour.outputs['Alpha'], shader.inputs['Alpha'])
    if 'orm' not in row:
        shader.inputs['Roughness'].default_value = .8
        return mat
    orm = image_node(assets/row['orm'], True)
    channels = nodes.new('ShaderNodeSeparateColor'); links.new(orm.outputs['Color'], channels.inputs[0])
    for channel, parameter, factor in [('Blue','Metallic',row['metallic']), ('Green','Roughness',row['roughness'])]:
        multiply = nodes.new('ShaderNodeMath'); multiply.operation = 'MULTIPLY'; multiply.inputs[1].default_value = factor
        links.new(channels.outputs[channel], multiply.inputs[0]); links.new(multiply.outputs[0], shader.inputs[parameter])
    normal = image_node(assets/row['normal'], True)
    mapping = nodes.new('ShaderNodeNormalMap'); mapping.inputs['Strength'].default_value = row['normal_scale']
    if row.get('normal_flip_y',False):
        channels=nodes.new('ShaderNodeSeparateColor');links.new(normal.outputs['Color'],channels.inputs[0])
        invert=nodes.new('ShaderNodeMath');invert.operation='SUBTRACT';invert.inputs[0].default_value=1;links.new(channels.outputs['Green'],invert.inputs[1])
        combine=nodes.new('ShaderNodeCombineColor');links.new(channels.outputs['Red'],combine.inputs['Red']);links.new(invert.outputs[0],combine.inputs['Green']);links.new(channels.outputs['Blue'],combine.inputs['Blue'])
        links.new(combine.outputs[0],mapping.inputs['Color'])
    else:links.new(normal.outputs['Color'], mapping.inputs['Color'])
    links.new(mapping.outputs['Normal'], shader.inputs['Normal'])
    return mat


def aim(obj, target=(0,0,0)):
    obj.rotation_euler = (Vector(target)-obj.location).to_track_quat('-Z', 'Y').to_euler()


def setup(size):
    bpy.ops.object.select_all(action='SELECT'); bpy.ops.object.delete(use_global=False)
    scene = bpy.context.scene
    scene.render.engine = 'CYCLES'; scene.cycles.device = 'CPU'; scene.cycles.samples = 32
    scene.cycles.use_denoising = True; scene.render.threads_mode = 'FIXED'; scene.render.threads = 4
    scene.render.resolution_x = scene.render.resolution_y = size; scene.render.resolution_percentage = 100
    scene.render.film_transparent = True
    scene.render.image_settings.file_format = 'PNG'; scene.render.image_settings.color_mode = 'RGBA'
    scene.render.image_settings.color_depth = '8'; scene.render.image_settings.compression = 90
    scene.view_settings.view_transform = 'Standard'
    scene.world.use_nodes = True
    scene.world.node_tree.nodes['Background'].inputs['Color'].default_value = (.7,.75,.85,1)
    scene.world.node_tree.nodes['Background'].inputs['Strength'].default_value = .6
    for name, location, energy, size in [('Key',(-3,-4,6),650,5),('Fill',(4,-1,3),350,4),('Rim',(1,4,4),500,3)]:
        light = bpy.data.lights.new(name, 'AREA'); light.energy = energy; light.shape = 'DISK'; light.size = size
        obj = bpy.data.objects.new(name, light); scene.collection.objects.link(obj); obj.location = location; aim(obj)
    camera = bpy.data.objects.new('IconCamera', bpy.data.cameras.new('IconCamera'))
    scene.collection.objects.link(camera); scene.camera = camera; camera.data.type = 'ORTHO'
    return scene, camera


def render(row, assets, output, scene, camera, temp, view='icon'):
    positions, normals, uv, indices, texture = read_yms(assets/row['mesh'])
    mesh = bpy.data.meshes.new(row['key']); mesh.from_pydata(positions.tolist(), [], indices.tolist()); mesh.update()
    uv_layer = mesh.uv_layers.new()
    for loop in mesh.loops:
        u, v = uv[loop.vertex_index]; uv_layer.data[loop.index].uv = (float(u), float(1-v))
    for polygon in mesh.polygons: polygon.use_smooth = True
    mesh.normals_split_custom_set_from_vertices(normals.tolist())
    obj = bpy.data.objects.new(row['key'], mesh); scene.collection.objects.link(obj)
    # Cycles may retain an image by filename between batch renders even when
    # its Blender datablock is new. Give each asset a distinct embedded atlas.
    colour_path = temp/(row['key']+'-colour.png'); colour_path.write_bytes(texture)
    mat = material(row, assets, colour_path); mesh.materials.append(mat)
    extent = np.ptp(positions, axis=0)
    # Look at the broad face of thin tools; give bulky props a three-quarter view.
    camera.location = (2,-7,3) if extent[1] < extent[0] else (7,-2,3)
    if row['shape'] not in ('tool','nail','wall'): camera.location = (4,-6,4)
    if view == 'icon' and row['key'] in ('jewelry_ring','necklace','bracelet','crown','sceptre','goblet','ornate_chair','cut_gem'):
        camera.location = (-4,6,4)
    if view != 'icon':
        camera.location = {'front': (3,-6,3), 'rear': (-3,6,3),
                           'side': (6,1,2), 'bottom': (3,-4,-5)}[view]
    aim(camera)
    if view == 'icon' and row['shape'] in ('tool','nail'):
        # A slight diagonal uses more of a small square for long shafts/blades.
        camera.rotation_euler.rotate_axis('Z', math.radians(-25))
    bpy.context.view_layer.update()
    view_matrix = np.array(camera.matrix_world.inverted())
    projected = (np.c_[positions,np.ones(len(positions))] @ view_matrix.T)[:,:2]
    camera.data.ortho_scale = float(max(np.ptp(projected,axis=0))/.82)
    # Centre the projected silhouette, not the perspective-dependent world bounds.
    centre = (projected.min(axis=0)+projected.max(axis=0))/2
    camera.location += camera.rotation_euler.to_matrix() @ Vector((centre[0],centre[1],0))
    scene.render.filepath = str(output/f"{view}_{row['key']}.png")
    bpy.ops.render.render(write_still=True)
    bpy.data.objects.remove(obj, do_unlink=True); bpy.data.meshes.remove(mesh); bpy.data.materials.remove(mat)
    for image in list(bpy.data.images):
        if image.users == 0: bpy.data.images.remove(image)
    print(f"ICON {row['key']} -> {scene.render.filepath}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--assets', type=Path, default=ROOT/'assets')
    parser.add_argument('--output', type=Path, default=ROOT/'assets')
    parser.add_argument('--size', type=int, default=64)
    parser.add_argument('--only', nargs='+')
    parser.add_argument('--views', nargs='+', choices=['icon','front','rear','side','bottom'], default=['icon'])
    args = parser.parse_args(sys.argv[sys.argv.index('--')+1:] if '--' in sys.argv else [])
    if args.size < 16 or args.size > 256: parser.error('Icon size must be 16–256')
    manifest=args.assets/'model-manifest.json'
    rows = (json.loads(manifest.read_text())+LEGACY_MODELS) if manifest.exists() else []
    rows += [dict(key=path.stem,type=int(path.stem[5:]),mesh=path.name,shape='garment',normal_scale=1,normal_flip_y=True,
                  normal=path.stem+'_normal.png',orm=path.stem+'_orm.png',metallic=1 if int(path.stem[5:])>=272 else 0,roughness=1)
             for path in sorted(args.assets.glob('worn_*.yms'))]
    if args.only:
        missing = set(args.only)-{row['key'] for row in rows}
        if missing: parser.error(f'Unknown model keys: {sorted(missing)}')
        rows = [row for row in rows if row['key'] in args.only]
    args.output.mkdir(parents=True, exist_ok=True)
    scene, camera = setup(args.size)
    with tempfile.TemporaryDirectory(prefix='yonder-icons-') as temp:
        for row in rows:
            for view in args.views: render(row,args.assets,args.output,scene,camera,Path(temp),view)


if __name__ == '__main__': main()
