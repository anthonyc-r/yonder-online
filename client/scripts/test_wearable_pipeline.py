#!/usr/bin/env python3
"""Exercise fitting and mirroring with a synthetic sleeve; never ships test art.
Run: blender -b --python client/scripts/test_wearable_pipeline.py
"""
import json,sys,tempfile
from pathlib import Path
from types import SimpleNamespace
sys.path.insert(0,str(Path(__file__).resolve().parent))
import bpy
import numpy as np
from mathutils import Vector
from fit_wearable import main,GAME_TO_BLENDER
from wearable_assets import ROOT,read,part_weights,mirror,validate_bundle

with tempfile.TemporaryDirectory(prefix='yonder-wearable-test-') as directory:
    root=Path(directory);rig=read(ROOT/'assets/player.yms');source=rig['vertices']
    parts=part_weights(source).argmax(axis=1)
    faces=[face for face in rig['indices'] if all(parts[i]==2 for i in face)]
    ids=np.array(faces).flatten()
    vertices=[tuple(GAME_TO_BLENDER @ Vector(source['p'][i]+source['n'][i]*.015)) for i in ids]
    bpy.ops.object.select_all(action='SELECT');bpy.ops.object.delete(use_global=False)
    mesh=bpy.data.meshes.new('Synthetic sleeve fixture');mesh.from_pydata(vertices,[],np.arange(len(ids)).reshape(-1,3).tolist());mesh.update()
    obj=bpy.data.objects.new('Fixture',mesh);bpy.context.collection.objects.link(obj);obj.select_set(True);bpy.context.view_layer.objects.active=obj
    uv=mesh.uv_layers.new(name='SourceUV')
    for loop,i in zip(mesh.loops,ids):uv.data[loop.index].uv=source['uv'][i]
    mat=bpy.data.materials.new('Fixture material');mat.use_nodes=True;mat.node_tree.nodes['Principled BSDF'].inputs['Base Color'].default_value=(.3,.12,.04,1);mesh.materials.append(mat)
    glb=root/'fixture.glb';bpy.ops.export_scene.gltf(filepath=str(glb),export_format='GLB',use_selection=True)
    fit=root/'fit.json';fit.write_text(json.dumps(dict(maximum_skin_distance=.2,
        weight_slices=[dict(at=.9,joint=14),dict(at=1.3,joint=13)])))
    main(SimpleNamespace(source=glb,type=264,transform=fit,output=root))
    arm=bpy.data.objects['Player rig'];assert len(arm.data.bones)==24
    assert len(bpy.data.actions)==len(rig['clips'])
    left=read(root/'worn_264.yms');mirror(root/'worn_264.yms',root/'worn_265.yms',dict(hide_body_triangles=[0]));right=read(root/'worn_265.yms')
    assert (root/'worn_265.coverage').read_bytes()[0]==1
    for vertex in left['vertices']:
        expected=np.clip((vertex['p'][1]-.9)/.4,0,1)
        assert abs(sum(w for j,w in zip(vertex['j'],vertex['w']) if j==13)-expected)<1e-5
    atlas=bpy.data.images.load(str(root/'worn_264_albedo.png'),check_existing=False)
    assert np.all(np.array(atlas.pixels[:])[3::4]>.999), 'Opaque cloth acquired cutout holes'
    assert right['vertices']['p'][:,0].mean()<0
    # The asymmetric canonical pose requires a bind-space correction, not
    # merely a global reflection. In particular, the wrists differ in Z.
    assert not np.allclose(left['vertices']['p'][:,2],right['vertices']['p'][:,2])
    assert np.array_equal(left['indices'][:,[0,2,1]],right['indices'])
    assert not np.array_equal(left['vertices']['j'],right['vertices']['j'])
    for slot,item in [(2,264),(3,265)]:
        result=validate_bundle(root/f'worn_{item}.yms',slot)
        assert result['covered_triangles']>0
    from render_item_icons import setup,render
    scene,camera=setup(64)
    render(dict(key='worn_264',mesh='worn_264.yms',shape='garment',normal='worn_264_normal.png',orm='worn_264_orm.png',metallic=0,roughness=1,normal_scale=1,normal_flip_y=True),root,root,scene,camera,root)
    assert (root/'icon_worn_264.png').stat().st_size>100
    print('PASS: synthetic fitting, 24-bone binding, all review clips, texture budgets, body coverage opposite-limb mapping and icon rendering')
