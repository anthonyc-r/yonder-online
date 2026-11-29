"""Fit a reviewed hollow headpiece to the canonical head, retaining its PBR.

The source is fitted from authored relative measurements, rigidly attached to
Head, and hides only the hairstyle. It never derives skin/face coverage by ray
casting into the hollow helmet.
"""
import hashlib,json
from pathlib import Path
import bpy,numpy as np
from mathutils import Vector
from fit_wearable import GAME_TO_BLENDER,bake,bind_review_rig
from wearable_assets import VERTEX,write,write_ground,read,validate_bundle,LIMITS
from wardrobe_shapes import head_measurements


def build_headwear(design,rig,region,avatar,profile_path,design_path,out):
    source=Path(design['source_asset'])
    if hashlib.sha256(source.read_bytes()).hexdigest()!=design['source_sha256']:
        raise ValueError('Authored headwear source changed; review the replacement')
    bpy.ops.object.select_all(action='SELECT');bpy.ops.object.delete(use_global=False)
    for action in list(bpy.data.actions):bpy.data.actions.remove(action)
    bpy.ops.import_scene.gltf(filepath=str(source.resolve()))
    objects=[o for o in bpy.context.scene.objects if o.type=='MESH']
    bpy.ops.object.select_all(action='DESELECT')
    for obj in objects:obj.select_set(True)
    bpy.context.view_layer.objects.active=objects[0];bpy.ops.object.join();obj=bpy.context.object
    bpy.ops.object.transform_apply(location=True,rotation=True,scale=True)
    points=np.array([GAME_TO_BLENDER.inverted()@v.co for v in obj.data.vertices])
    lo,hi=head_measurements(rig,region);span=hi-lo;fit=design['source_fit']
    size=span*np.array(fit['relative_size']);centre=(lo+hi)/2+span*np.array(fit['relative_offset'])
    scale=size/np.ptp(points,axis=0);offset=centre-(points.min(0)+points.max(0))/2*scale
    obj.scale=(scale[0],scale[2],scale[1]);obj.location=GAME_TO_BLENDER@Vector(offset)
    # Transform the whole object so the original texture coordinates remain
    # intact while fitting its proportions to the selected avatar.
    bpy.ops.object.transform_apply(location=True,rotation=True,scale=True)
    # Meshy duplicates vertices along many source UV boundaries. Weld their
    # positions before atlas packing; otherwise smart_project treats almost
    # every triangle as an island and destroys the 512px texture's detail.
    bpy.ops.object.mode_set(mode='EDIT');bpy.ops.mesh.select_all(action='SELECT');bpy.ops.mesh.remove_doubles(threshold=.00001);bpy.ops.object.mode_set(mode='OBJECT')
    bpy.ops.object.modifier_add(type='TRIANGULATE');bpy.ops.object.modifier_apply(modifier=obj.modifiers[-1].name)
    if len(obj.data.polygons)>LIMITS[0]:raise ValueError('Reviewed helmet exceeds headwear triangle budget')
    if obj.data.has_custom_normals:bpy.ops.mesh.customdata_custom_splitnormals_clear()
    for face in obj.data.polygons:face.use_smooth=True
    obj.data.set_sharp_from_angle(angle=1.1)
    obj.data.update()
    original=obj.data.uv_layers.active.name
    for mat in obj.data.materials:
        uv=mat.node_tree.nodes.new('ShaderNodeUVMap');uv.uv_map=original
        for node in list(mat.node_tree.nodes):
            if node.type=='TEX_IMAGE' and not node.inputs['Vector'].is_linked:mat.node_tree.links.new(uv.outputs['UV'],node.inputs['Vector'])
            if node.type=='NORMAL_MAP':
                node.uv_map=original
                # The generated tangent detail is unstable across this coarse
                # remesh's UV splits. Keep the reviewed smooth metal geometry
                # and baked colour/roughness rather than amplifying creases.
                node.inputs['Strength'].default_value=0
    obj.data.uv_layers.new(name='RuntimeAtlas');obj.data.uv_layers.active=obj.data.uv_layers['RuntimeAtlas'];obj.data.uv_layers['RuntimeAtlas'].active_render=True
    bpy.ops.object.mode_set(mode='EDIT');bpy.ops.mesh.select_all(action='SELECT');bpy.ops.uv.smart_project(angle_limit=1.1,island_margin=.025);bpy.ops.object.mode_set(mode='OBJECT')
    bpy.context.scene.render.threads_mode='FIXED';bpy.context.scene.render.threads=4
    prefix=f"worn_{design['type']}"
    for kind in ['albedo','orm']:bake(obj,512,kind,out/(prefix+'_'+kind+'.png'))
    normal_image=bpy.data.images.new('Sallet smooth normal',width=512,height=512,alpha=True)
    normal_image.colorspace_settings.name='Non-Color'
    normal_image.pixels.foreach_set(np.tile(np.array([.5,.5,1,1],dtype=np.float32),512*512))
    normal_image.filepath_raw=str(out/(prefix+'_normal.png'));normal_image.file_format='PNG';normal_image.save()
    rows=[];uv=obj.data.uv_layers.active.data
    for face in obj.data.polygons:
        for loop in face.loop_indices:
            vertex=obj.data.loops[loop].vertex_index
            point=GAME_TO_BLENDER.inverted()@obj.data.vertices[vertex].co
            normal=GAME_TO_BLENDER.inverted()@obj.data.corner_normals[loop].vector
            rows.append((point,normal,(uv[loop].uv.x,1-uv[loop].uv.y),(21,0,0,0),(1,0,0,0)))
    array=np.empty(len(rows),dtype=VERTEX)
    for i,row in enumerate(rows):
        for name,value in zip(['p','n','uv','j','w'],row):array[name][i]=value
    faces=np.arange(len(rows),dtype='<u4').reshape(-1,3)
    write(out/(prefix+'.yms'),array,faces,rig,(out/(prefix+'_albedo.png')).read_bytes())
    coverage=bytearray(len(rig['indices']))
    for index in region['faces']:coverage[index]=1
    (out/(prefix+'.coverage')).write_bytes(coverage)
    write_ground(out/f"dropped_{design['type']}.yms",read(out/(prefix+'.yms')))
    bind_review_rig(obj,rig,array)
    bpy.ops.wm.save_as_mainfile(filepath=str((out/(prefix+'.blend')).resolve()),compress=True)
    digest=lambda path:hashlib.sha256(Path(path).read_bytes()).hexdigest()
    report=validate_bundle(out/(prefix+'.yms'),0,avatar)
    report.update(method='reviewed_rigid_headwear',avatar_sha256=digest(avatar),profile_sha256=digest(profile_path),design_sha256=digest(design_path),design=design,visual_review='pending')
    (out/(prefix+'.json')).write_text(json.dumps(report,indent=2)+'\n')
    print(f"FITTED {design['type']}: {len(faces)} triangles, rigid Head attachment",flush=True)
    return report
