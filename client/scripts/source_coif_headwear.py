"""Fit a reviewed hollow cloth coif with exact conservative hair coverage."""
import hashlib,json
from pathlib import Path
import bpy,numpy as np
from mathutils import Vector
from fit_wearable import GAME_TO_BLENDER,bake,bind_review_rig
from wearable_assets import VERTEX,write,write_ground,read,validate_bundle,LIMITS
from wardrobe_shapes import head_measurements
from mathutils.bvhtree import BVHTree


def load_fitted_coif(design,rig,region):
    source=Path(design['headwear_source'])
    if hashlib.sha256(source.read_bytes()).hexdigest()!=design['headwear_source_sha256']:
        raise ValueError('Reviewed coif source changed; review the replacement')
    bpy.ops.object.select_all(action='SELECT');bpy.ops.object.delete(use_global=False)
    for action in list(bpy.data.actions):bpy.data.actions.remove(action)
    bpy.ops.import_scene.gltf(filepath=str(source.resolve()))
    objects=[o for o in bpy.context.scene.objects if o.type=='MESH']
    bpy.ops.object.select_all(action='DESELECT')
    for obj in objects:obj.select_set(True)
    bpy.context.view_layer.objects.active=objects[0];bpy.ops.object.join();obj=bpy.context.object
    bpy.ops.object.transform_apply(location=True,rotation=True,scale=True)
    points=np.array([GAME_TO_BLENDER.inverted()@v.co for v in obj.data.vertices])
    lo,hi=head_measurements(rig,region);span=hi-lo;fit=design['headwear_source_fit']
    size=span*np.array(fit['relative_size']);centre=(lo+hi)/2+span*np.array(fit['relative_offset'])
    scale=size/np.ptp(points,axis=0);offset=centre-(points.min(0)+points.max(0))/2*scale
    obj.scale=(scale[0],scale[2],scale[1]);obj.location=GAME_TO_BLENDER@Vector(offset)
    # Transform the whole object so the original texture coordinates remain
    # intact while fitting its proportions to the selected avatar.
    bpy.ops.object.transform_apply(location=True,rotation=True,scale=True)
    fitted=np.array([GAME_TO_BLENDER.inverted()@v.co for v in obj.data.vertices])
    fitted=fit_hair_envelope(fitted,rig,region)
    for vertex,point in zip(obj.data.vertices,fitted):vertex.co=GAME_TO_BLENDER@Vector(point)
    obj.data.update()
    # Meshy duplicates vertices along many source UV boundaries. Weld their
    # positions before atlas packing; otherwise smart_project treats almost
    # every triangle as an island and destroys the 512px texture's detail.
    bpy.ops.object.mode_set(mode='EDIT');bpy.ops.mesh.select_all(action='SELECT');bpy.ops.mesh.remove_doubles(threshold=.00001);bpy.ops.object.mode_set(mode='OBJECT')
    bpy.ops.object.modifier_add(type='TRIANGULATE');bpy.ops.object.modifier_apply(modifier=obj.modifiers[-1].name)
    if len(obj.data.polygons)>LIMITS[0]:raise ValueError('Reviewed coif exceeds headwear triangle budget')
    return obj


def source_geometry(design,rig,region):
    obj=load_fitted_coif(design,rig,region)
    p=np.array([GAME_TO_BLENDER.inverted()@v.co for v in obj.data.vertices]);f=np.array([list(face.vertices) for face in obj.data.polygons]);w=np.zeros((len(p),24));w[:,21]=1
    return p,w,f,np.array([face.material_index for face in obj.data.polygons])


def build_source_coif(design,rig,region,avatar,profile_path,design_path,out):
    obj=load_fitted_coif(design,rig,region)
    if design['material']=='quilt':
        from sewn_headwear import material
        obj.data.materials.clear();obj.data.materials.append(material('quilt'))
        for face in obj.data.polygons:face.material_index=0
    if obj.data.has_custom_normals:bpy.ops.mesh.customdata_custom_splitnormals_clear()
    for face in obj.data.polygons:face.use_smooth=True
    obj.data.set_sharp_from_angle(angle=1.1)
    obj.data.update()
    original=obj.data.uv_layers.active.name
    if design['material']=='linen':
        for mat in obj.data.materials:
            shader=next(n for n in mat.node_tree.nodes if n.type=='BSDF_PRINCIPLED')
            socket=shader.inputs['Base Color']
            if socket.is_linked:
                source=socket.links[0].from_socket
                floor=mat.node_tree.nodes.new('ShaderNodeMixRGB');floor.blend_type='LIGHTEN';floor.inputs[0].default_value=1;floor.inputs[2].default_value=(.34,.31,.26,1)
                mat.node_tree.links.new(source,floor.inputs[1]);mat.node_tree.links.new(floor.outputs[0],socket)
    for mat in obj.data.materials:
        uv=mat.node_tree.nodes.new('ShaderNodeUVMap');uv.uv_map=original
        for node in list(mat.node_tree.nodes):
            if node.type=='TEX_IMAGE' and not node.inputs['Vector'].is_linked:mat.node_tree.links.new(uv.outputs['UV'],node.inputs['Vector'])
            if node.type=='NORMAL_MAP':
                node.uv_map=original
                # Retain restrained high-frequency woven cloth normal detail.
                node.inputs['Strength'].default_value=.6
    obj.data.uv_layers.new(name='RuntimeAtlas');obj.data.uv_layers.active=obj.data.uv_layers['RuntimeAtlas'];obj.data.uv_layers['RuntimeAtlas'].active_render=True
    bpy.ops.object.mode_set(mode='EDIT');bpy.ops.mesh.select_all(action='SELECT');bpy.ops.uv.smart_project(angle_limit=1.1,island_margin=.025);bpy.ops.object.mode_set(mode='OBJECT')
    bpy.context.scene.render.threads_mode='FIXED';bpy.context.scene.render.threads=4
    prefix=f"worn_{design['type']}"
    for kind in ['albedo','normal','orm']:bake(obj,512,kind,out/(prefix+'_'+kind+'.png'))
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
    intended=source_hair_coverage(rig,region,array['p'],faces)
    for index in intended:coverage[index]=1
    (out/(prefix+'.coverage')).write_bytes(coverage)
    write_ground(out/f"dropped_{design['type']}.yms",read(out/(prefix+'.yms')))
    bind_review_rig(obj,rig,array)
    bpy.ops.wm.save_as_mainfile(filepath=str((out/(prefix+'.blend')).resolve()),compress=True)
    digest=lambda path:hashlib.sha256(Path(path).read_bytes()).hexdigest()
    report=validate_bundle(out/(prefix+'.yms'),0,avatar)
    report.update(method='reviewed_sewn_source_headwear',avatar_sha256=digest(avatar),profile_sha256=digest(profile_path),design_sha256=digest(design_path),design=design,intended_covered_faces=intended,coverage_contract='hair candidates with all vertices behind outward coif shell within 60mm',visual_review='pending')
    (out/(prefix+'.json')).write_text(json.dumps(report,indent=2)+'\n')
    print(f"FITTED {design['type']}: {len(faces)} triangles, rigid Head attachment",flush=True)
    return report


def source_hair_coverage(rig,region,points,faces):
    """Only hide complete candidate triangles occluded by the nearby cloth.

    Outward rays cannot add facial/neck triangles, and the 60mm travel bound
    prevents the back of the hollow coif from being mistaken for face coverage.
    """
    tree=BVHTree.FromPolygons([Vector(p) for p in points],faces.tolist(),all_triangles=True)
    covered=[];v=rig['vertices'];lo,hi=head_measurements(rig,region)
    centre=Vector(((lo[0]+hi[0])/2,hi[1]-(hi[1]-lo[1])*.365,(lo[2]+hi[2])/2))
    for fi in region['faces']:
        hidden=True
        for vi in rig['indices'][fi]:
            point=Vector(v['p'][vi]);normal=(point-centre).normalized()
            hit,_,_,distance=tree.ray_cast(point-normal*.0015,normal,.06)
            if hit is None or distance<.0005:hidden=False;break
            if point.z>centre.z and point.y<hi[1]-.035:
                front,_,_,_=tree.ray_cast(point-Vector((0,0,.0015)),Vector((0,0,1)),.08)
                if front is None:hidden=False;break
        if hidden:covered.append(fi)
    return covered


def fit_hair_envelope(points,rig,region):
    """Preserve folds while fitting the coif outside the native scalp envelope.

    A shared radial displacement field moves lining and outer cloth together;
    it does not collapse them onto the same shrinkwrap surface. The chin ties
    below the scalp are excluded, so the face opening stays authored.
    """
    lo,hi=head_measurements(rig,region)
    centre=np.array([(lo[0]+hi[0])/2,hi[1]-(hi[1]-lo[1])*.365,(lo[2]+hi[2])/2])
    scalp=rig['vertices']['p'][np.unique(rig['indices'][region['faces']])]
    sd=scalp-centre;sr=np.linalg.norm(sd,axis=1);su=sd/sr[:,None]
    pd=points-centre;pr=np.linalg.norm(pd,axis=1);pu=pd/pr[:,None];raw=np.zeros(len(points))
    for i,u in enumerate(pu):
        hair=(su@u)>.985;cloth=(pu@u)>.995
        if not hair.any() or not cloth.any():continue
        raw[i]=np.clip(np.max(sd[hair]@u)+.005-np.max(pd[cloth]@u),0,.035)
    # Smooth over angle, independent of radius. Inner and outer intersections
    # cannot swap radial order under this shared continuous displacement field.
    result=points.copy()
    for i,u in enumerate(pu):
        kernel=np.exp(65*((pu@u)-1));delta=float(kernel@raw/kernel.sum())
        fade=1. if u[2]<0 else np.clip((u[1]+.85)/.30,0,1);delta=(delta+.002)*fade if delta>.0005 else 0
        result[i]+=u*delta
    return result
