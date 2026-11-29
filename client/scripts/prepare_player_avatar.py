#!/usr/bin/env python3
"""Build a packed, modular Blender master and a body-specific fitting profile.

Run with Blender after import_player_avatar.py. All source topology selections
are recorded in the profile and guarded by the exported avatar's SHA-256.
"""
import argparse
import hashlib
import json
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import bpy,bmesh
import numpy as np
from mathutils import Vector
from wearable_assets import read,SLOTS
from wardrobe_shapes import wardrobe_profile
from avatar_regions import native_regions
from fit_wearable import GAME_TO_BLENDER,bind_review_rig


def main(args):
    folder=args.assets.resolve(); rig=read(folder/'player.yms');source=rig['vertices'];faces=rig['indices']
    manifest=json.loads((folder/'avatar-source.json').read_text());selection=manifest['selections']
    bpy.ops.wm.read_factory_settings(use_empty=True)
    base=bpy.data.materials.new('Avatar source');base.use_nodes=True
    nodes,links=base.node_tree.nodes,base.node_tree.links;shader=nodes.get('Principled BSDF')
    for kind in ['albedo','normal','orm']:
        image=bpy.data.images.load(str(folder/f'player_{kind}.png'));image.pack()
        tex=nodes.new('ShaderNodeTexImage');tex.image=image
        if kind=='albedo':links.new(tex.outputs['Color'],shader.inputs['Base Color'])
        else:
            image.colorspace_settings.name='Non-Color'
            split=nodes.new('ShaderNodeSeparateColor');links.new(tex.outputs['Color'],split.inputs[0])
            if kind=='orm':
                links.new(split.outputs['Green'],shader.inputs['Roughness']);links.new(split.outputs['Blue'],shader.inputs['Metallic'])
            else:
                # Stored normals have runtime's flipped green channel.
                inv=nodes.new('ShaderNodeMath');inv.operation='SUBTRACT';inv.inputs[0].default_value=1;links.new(split.outputs['Green'],inv.inputs[1])
                combine=nodes.new('ShaderNodeCombineColor');links.new(split.outputs['Red'],combine.inputs['Red']);links.new(inv.outputs[0],combine.inputs['Green']);links.new(split.outputs['Blue'],combine.inputs['Blue'])
                normal=nodes.new('ShaderNodeNormalMap');links.new(combine.outputs[0],normal.inputs['Color']);links.new(normal.outputs[0],shader.inputs['Normal'])
    base_label='Linen underlayer' if manifest.get('source_kind')=='meshy_native24_linen' else 'Base suit'
    materials={name:base.copy() for name in ['Skin',base_label,'Hair']}
    for name,mat in materials.items():mat.name=name
    skin_faces=set(selection['skin'])
    objects=[]
    for part in ['body','head','hair']:
        selected=selection[part];indices=faces[selected];used=np.unique(indices);lookup=np.full(len(source),-1);lookup[used]=np.arange(len(used))
        mesh=bpy.data.meshes.new(part+' geometry');mesh.from_pydata([GAME_TO_BLENDER@Vector(p) for p in source['p'][used]],[],lookup[indices].tolist());mesh.update()
        obj=bpy.data.objects.new(part.title(),mesh);bpy.context.collection.objects.link(obj);objects.append(obj)
        for mat in materials.values():mesh.materials.append(mat)
        uv=mesh.uv_layers.new(name='Avatar UV')
        for loop in mesh.loops:
            u,v=source['uv'][used[loop.vertex_index]];uv.data[loop.index].uv=(float(u),float(1-v))
        for poly,original in zip(mesh.polygons,selected):poly.use_smooth=True;poly.material_index=2 if part=='hair' else 0 if original in skin_faces else 1
        mesh.normals_split_custom_set_from_vertices([GAME_TO_BLENDER@Vector(n) for n in source['n'][used]])
        obj['source_face_ids']=selected;obj['avatar_sha256']=manifest['avatar_sha256']
        if part=='body':
            arm=bind_review_rig(obj,rig,source[indices.ravel()])
            bpy.data.objects.remove(bpy.data.objects['Body reference (unchanged)'],do_unlink=True)
        else:
            groups=[obj.vertex_groups.new(name=n) for n in manifest['bone_names']]
            for i,row in enumerate(source[used]):
                for j,w in zip(row['j'],row['w']):
                    if w>0:groups[int(j)].add([i],float(w),'REPLACE')
            obj.modifiers.new('Shared avatar rig','ARMATURE').object=arm
        # Stable interface: replacement heads retain the exact neck boundary.
        obj['customisation_role']={'body':base_label+' and exposed hands; edit materials independently.',
                                  'head':'Replaceable head; preserve Neck seam vertex group.',
                                  'hair':'Replaceable hairstyle; source includes fused scalp areas.'}[part]
        if part in ['body','head']:
            neck=obj.vertex_groups.new(name='Neck seam')
            opposite=set(faces[selection['head']+selection['hair']].ravel()) if part=='body' else set(faces[selection['body']].ravel())
            seam=[i for i,v in enumerate(used) if int(v) in opposite]
            if seam:neck.add(seam,1,'REPLACE')
    arm.data.pose_position='REST';bpy.context.scene.render.fps=30
    # The generated hairstyle replaced part of the skull. Supply an inner scalp
    # for future hairstyles instead of requiring a new whole character model.
    bpy.ops.mesh.primitive_uv_sphere_add(segments=40,ring_count=24,location=(0,-.005,1.575),scale=(.077,.083,.100))
    scalp=bpy.context.object;scalp.name='Scalp';bpy.ops.object.transform_apply(location=True,rotation=True,scale=True)
    bm=bmesh.new();bm.from_mesh(scalp.data)
    remove=[f for f in bm.faces if (f.calc_center_median().z<1.605 and f.calc_center_median().y<-.005) or f.calc_center_median().z<1.485]
    bmesh.ops.delete(bm,geom=remove,context='FACES');bm.to_mesh(scalp.data);bm.free()
    mat=bpy.data.materials.new('Scalp skin');mat.use_nodes=True;shader=mat.node_tree.nodes['Principled BSDF']
    # Sample the source forehead, so the under-hair repair uses its skin palette.
    nearest=int(np.argmin(np.linalg.norm(source['p']-np.array([0,1.60,.086]),axis=1)))
    u,v=source['uv'][nearest];im=bpy.data.images.get('player_albedo.png');pixels=np.array(im.pixels[:]).reshape(im.size[1],im.size[0],4)
    rgb=pixels[int((1-v)*(im.size[1]-1)),int(u*(im.size[0]-1)),:3]
    linear=np.where(rgb<=.04045,rgb/12.92,((rgb+.055)/1.055)**2.4)
    shader.inputs['Base Color'].default_value=(*linear,1);shader.inputs['Roughness'].default_value=.8
    scalp.data.materials.append(mat)
    for f in scalp.data.polygons:f.use_smooth=True
    scalp.vertex_groups.new(name='Head').add(list(range(len(scalp.data.vertices))),1,'REPLACE')
    scalp.modifiers.new('Shared avatar rig','ARMATURE').object=arm
    scalp['customisation_role']='Inner scalp fitting guide. Hairline/ear/neck transitions need artist cleanup before a bald option ships.'
    scalp.name='Scalp fitting guide';scalp.hide_render=True;scalp.hide_set(True)
    # All ten independently worn regions. The initial four designs use torso
    # and hands; remaining labels establish body ownership, not completed art.
    p=source['p'][faces].mean(axis=1);x,y,z=p.T
    fitting=manifest.get('fitting',{})
    head=y>fitting.get('neck_height',1.425)
    wrist=np.where(x>0,fitting.get('left_wrist_height',.935),fitting.get('right_wrist_height',.935))
    hands=(np.abs(x)>.24)&(y>.65)&(y<wrist)
    arm_weights=np.sum(source['w']*np.isin(source['j'],[12,13,14,16,17,18]),axis=1)
    arm_face_weight=arm_weights[faces].mean(axis=1)
    hip=fitting.get('waist_height',.84)
    torso=(y>hip)&~head&~hands&((np.abs(x)<.17+.12*(y-1.13))|(arm_face_weight<.25))
    feet=y<fitting.get('ankle_height',.17)
    legs=(y<=hip)&~hands&~feet
    arms=~head&~hands&~torso&~feet&~legs
    masks=[head,torso,arms&(x>0),arms&(x<=0),hands&(x>0),hands&(x<=0),
           legs&(x>0),legs&(x<=0),feet&(x>0),feet&(x<=0)]
    ownership=[]
    if fitting:
        native,ownership=native_regions(source,faces,fitting)
        masks=[native[name] for name in SLOTS]
    if not np.all(np.sum(masks,axis=0)==1):raise ValueError('Body regions must partition every face exactly once')
    profile=dict(schema=1,avatar_sha256=manifest['avatar_sha256'],
                 notes=base_label+' source geometry. Dense fitting surfaces are reduced with locked original seams; no additional subdivision is needed.',regions={})
    for slot,(name,mask) in enumerate(zip(SLOTS,masks)):
        selected=np.flatnonzero(mask).tolist()
        profile['regions'][name]={'faces':selected,'boundary':'source_seam','max_subdivide':0}
        if name=='torso':profile['regions'][name]['surface_triangles']=940
        if 'hand' in name:profile['regions'][name]['surface_triangles']=380
        # Face attributes survive authoring and make selections visible in Blender.
        for obj in objects:
            attr=obj.data.attributes.new('region_'+name,'BOOLEAN','FACE')
            attr.data.foreach_set('value',[bool(mask[i]) for i in obj['source_face_ids']])
    wardrobe_profile(profile,manifest)
    if fitting:
        # Preserve the generated folds and finger/thumb silhouette directly;
        # collapsing to a coarse cage and subdividing creates visible fans.
        for name,target in [('torso',2000),('left_arm',900),('right_arm',900),
                            ('left_hand',1000),('right_hand',1000)]:
            profile['regions'][name]['surface_triangles']=target
        profile['ownership_repair']=ownership
    args.profile.parent.mkdir(parents=True,exist_ok=True);args.profile.write_text(json.dumps(profile,indent=2)+'\n')
    note=bpy.data.texts.new('AVATAR_README')
    note.write('Modular avatar master: Body, Head and Hair share one 24-bone rig and eight actions.\n'
               f'Materials: Skin, {base_label}, Hair. Source textures are packed.\n'
               'Neck seam groups and region_* face attributes are authoring contracts.\n'
               'No morphs or bare body are supplied; preserve topology when authoring variants.\n'
               'Hidden Scalp fitting guide supplies an inner crown. Its hairline, ear and neck transitions still require cleanup for a bald option.\n')
    bpy.ops.object.select_all(action='DESELECT');objects[0].select_set(True);bpy.context.view_layer.objects.active=objects[0]
    bpy.ops.wm.save_as_mainfile(filepath=str(folder/'avatar-master.blend'),compress=True)
    print('PROFILE',[(k,len(v['faces'])) for k,v in profile['regions'].items()])


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--assets',required=True,type=Path);parser.add_argument('--profile',required=True,type=Path)
    main(parser.parse_args(sys.argv[sys.argv.index('--')+1:]))
