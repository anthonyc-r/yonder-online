#!/usr/bin/env python3
"""Blender fitting/baking pipeline for reviewed Meshy T2 source GLBs.

blender -b --python client/scripts/fit_wearable.py -- --source source.glb \
  --type 243 --transform fit.json --output client/assets

fit.json specifies explicit game-space rotation_degrees, scale and translation.
It must be authored/reviewed for each source; this tool does not claim automatic
anatomical fitting. A Blender scene is saved beside outputs for seam/clip review.
"""
import argparse,hashlib,json,math,struct,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import bpy,bmesh
import numpy as np
from mathutils import Matrix,Vector,Euler,Quaternion
from mathutils.bvhtree import BVHTree
from wearable_assets import ROOT,VERTEX,SLOTS,LIMITS,read,write,validate_bundle,part_weights,surface_coverage,write_ground

GAME_TO_BLENDER=Matrix(((1,0,0),(0,0,-1),(0,1,0)))

def bake(obj,size,kind,path):
    image=bpy.data.images.new('wearable_'+kind,width=size,height=size,alpha=True)
    image.colorspace_settings.name='sRGB' if kind=='albedo' else 'Non-Color'
    restores=[]
    for material in obj.data.materials:
        nodes,links=material.node_tree.nodes,material.node_tree.links
        tex=nodes.new('ShaderNodeTexImage');tex.image=image;nodes.active=tex
        if kind in ['albedo','orm']:
            shader=next(n for n in nodes if n.type=='BSDF_PRINCIPLED');output=next(n for n in nodes if n.type=='OUTPUT_MATERIAL')
            restores.append((material,[link.from_socket for link in output.inputs['Surface'].links]))
            emission=nodes.new('ShaderNodeEmission')
            if kind=='albedo':
                # Diffuse baking darkens metals by their missing diffuse lobe.
                # Base colour must survive independently of metallic response.
                socket=shader.inputs['Base Color']
                if socket.is_linked:links.new(socket.links[0].from_socket,emission.inputs['Color'])
                else:emission.inputs['Color'].default_value=socket.default_value
            else:
                colour=nodes.new('ShaderNodeCombineColor');colour.inputs['Red'].default_value=1
                for name,channel in [('Roughness','Green'),('Metallic','Blue')]:
                    socket=shader.inputs[name]
                    if socket.is_linked:links.new(socket.links[0].from_socket,colour.inputs[channel])
                    else:colour.inputs[channel].default_value=socket.default_value
                links.new(colour.outputs[0],emission.inputs['Color'])
            links.new(emission.outputs[0],output.inputs['Surface'])
    scene=bpy.context.scene;scene.render.engine='CYCLES';scene.cycles.samples=8
    scene.render.bake.use_pass_direct=False;scene.render.bake.use_pass_indirect=False;scene.render.bake.use_pass_color=True;scene.render.bake.margin=8
    # Runtime UV V increases downwards, so its tangent bitangent is inverted.
    scene.render.bake.normal_g='NEG_Y'
    bpy.ops.object.bake(type={'albedo':'EMIT','normal':'NORMAL','orm':'EMIT'}[kind])
    # Wearable openings are geometry. Transparent atlas gutters otherwise
    # punch holes through opaque cloth in the runtime's cutout mip sampling.
    pixels=np.array(image.pixels[:],dtype=np.float32).reshape(-1,4);pixels[:,3]=1
    image.pixels.foreach_set(pixels.ravel())
    image.filepath_raw=str(path);image.file_format='PNG';image.save()
    for material,sources in restores:
        output=next(n for n in material.node_tree.nodes if n.type=='OUTPUT_MATERIAL')
        for link in list(output.inputs['Surface'].links):material.node_tree.links.remove(link)
        if sources:material.node_tree.links.new(sources[0],output.inputs['Surface'])

def bind_review_rig(obj,rig,loop_vertices):
    """Install the exact bind hierarchy and all clips in the review .blend."""
    conversion=GAME_TO_BLENDER.to_4x4();inverse=conversion.inverted()
    names=[b[0].split(b'\0')[0].decode() for b in rig['bones']]
    parents=[b[1] for b in rig['bones']]
    def local(index,delta=None):
        b=rig['bones'][index][3:];d=delta if delta is not None else (0,0,0,0,0,0,1,1,1,1)
        return Matrix.LocRotScale(Vector(b[:3])+Vector(d[:3]),Quaternion((b[6],*b[3:6])) @ Quaternion((d[6],*d[3:6])),Vector([b[7+i]*d[7+i] for i in range(3)]))
    def world(index,locals,cache):
        if index not in cache:cache[index]=(world(parents[index],locals,cache) @ locals[index]) if parents[index]>=0 else locals[index]
        return cache[index]
    binds=[local(i) for i in range(24)];cache={}
    bpy.ops.object.select_all(action='DESELECT')
    armature=bpy.data.armatures.new('Canonical24');arm=bpy.data.objects.new('Player rig',armature);bpy.context.collection.objects.link(arm)
    bpy.context.view_layer.objects.active=arm;arm.select_set(True);bpy.ops.object.mode_set(mode='EDIT')
    for i,name in enumerate(names):
        bone=armature.edit_bones.new(name);bone.head=(0,0,0);bone.tail=(0,.1,0)
        bone.matrix=conversion @ world(i,binds,cache) @ inverse;bone.length=.1
    for i,parent in enumerate(parents):
        if parent>=0:armature.edit_bones[names[i]].parent=armature.edit_bones[names[parent]]
    bpy.ops.object.mode_set(mode='OBJECT');arm.show_in_front=True
    def skin(mesh,rows):
        groups=[mesh.vertex_groups.new(name=n) for n in names]
        for index,joints,weights in rows:
            for j,w in zip(joints,weights):
                if w>0:groups[int(j)].add([int(index)],float(w),'REPLACE')
        mod=mesh.modifiers.new('Canonical skin','ARMATURE');mod.object=arm
    skin(obj,[(loop.vertex_index,v['j'],v['w']) for loop,v in zip(obj.data.loops,loop_vertices)])
    body_data=bpy.data.meshes.new('Original body');source=rig['vertices']
    body_data.from_pydata([tuple(GAME_TO_BLENDER @ Vector(v)) for v in source['p']],[],rig['indices'].tolist());body_data.update()
    body=bpy.data.objects.new('Body reference (unchanged)',body_data);bpy.context.collection.objects.link(body)
    skin(body,[(i,v['j'],v['w']) for i,v in enumerate(source)]);body.display_type='WIRE';body.hide_render=True
    # YMS tracks store local deltas, including ancestor motion. Bake review
    # actions at 30 Hz, preserving the unmodified source clips in runtime YMS.
    data=rig['animations'];offset=0;arm.animation_data_create();actions=[]
    for name,duration in rig['clips']:
        _,_,count=struct.unpack_from('<32sfI',data,offset);offset+=40;tracks={}
        for _ in range(count):
            bone,_,keys=struct.unpack_from('<HHI',data,offset);offset+=8
            tracks[bone]=[struct.unpack_from('<11f',data,offset+k*44) for k in range(keys)];offset+=keys*44
        action=bpy.data.actions.new(name);action.use_fake_user=True;arm.animation_data.action=action;actions.append(action)
        frames=math.ceil(duration*30);check_poses={}
        for frame in range(frames+1):
            time=min(duration,frame/30);locals=[]
            for i in range(24):
                keys=tracks.get(i,[]);delta=None
                if keys:
                    right=next((k for k,key in enumerate(keys) if key[0]>=time),len(keys)-1);left=max(0,right-1)
                    a,b=keys[left],keys[right];f=0 if b[0]==a[0] else max(0,min(1,(time-a[0])/(b[0]-a[0])))
                    delta=[a[j]+(b[j]-a[j])*f for j in range(1,11)]
                    q=Quaternion((a[7],*a[4:7])).slerp(Quaternion((b[7],*b[4:7])),f)
                    delta[3:7]=[q.x,q.y,q.z,q.w]
                locals.append(local(i,delta))
            for i,name in enumerate(names):
                bone=arm.pose.bones[name];bone.rotation_mode='QUATERNION'
                # Set local basis directly: assigning world matrices while
                # parents still await dependency-graph evaluation corrupts
                # child poses and carries the previous clip into the next.
                bone.matrix_basis=(conversion @ binds[i] @ inverse).inverted() @ (conversion @ locals[i] @ inverse)
                for channel in ['location','rotation_quaternion','scale']:bone.keyframe_insert(data_path=channel,frame=frame)
            if frame in {0,frames//2,frames}:
                current={};check_poses[frame]=[conversion @ world(i,locals,current) @ inverse for i in range(24)]
        for frame,expected in check_poses.items():
            bpy.context.scene.frame_set(frame);bpy.context.view_layer.update()
            for i,name in enumerate(names):
                if not np.allclose(np.array(arm.pose.bones[name].matrix),np.array(expected[i]),atol=2e-4):
                    raise ValueError(f'Review action {action.name} does not match canonical pose: {name}, frame {frame}')
    arm.animation_data.action=actions[0];bpy.context.scene.frame_set(0)
    return arm

def main(args):
    if not 242<=args.type<292:raise ValueError('Expected a wearable item ID')
    slot=(args.type-242)%10;fit=json.loads(args.transform.read_text());rig=read(ROOT/'assets/player.yms')
    bpy.ops.object.select_all(action='SELECT');bpy.ops.object.delete(use_global=False)
    for action in list(bpy.data.actions):bpy.data.actions.remove(action)
    bpy.ops.import_scene.gltf(filepath=str(args.source.resolve()))
    objects=[o for o in bpy.context.scene.objects if o.type=='MESH']
    if not objects:raise ValueError('No source mesh')
    bpy.ops.object.select_all(action='DESELECT')
    for obj in objects:obj.select_set(True)
    bpy.context.view_layer.objects.active=objects[0];bpy.ops.object.join();obj=bpy.context.object
    bpy.ops.object.transform_apply(location=True,rotation=True,scale=True)
    # glTF importer already converts Y-up into Blender Z-up. Fit in game space.
    rotation=Euler([math.radians(v) for v in fit.get('rotation_degrees',[0,0,0])],'XYZ').to_matrix()
    scale=Matrix.Diagonal(Vector(fit.get('scale',[1,1,1])))
    transform=GAME_TO_BLENDER @ rotation @ scale @ GAME_TO_BLENDER.inverted()
    shift=GAME_TO_BLENDER @ Vector(fit.get('translation',[0,0,0]))
    for vertex in obj.data.vertices:vertex.co=transform @ vertex.co+shift
    # Optional artist-authored cross-section cage. Source centres and target
    # centres are explicit game-space measurements, never inferred anatomy.
    if 'cage' in fit:
        cage=fit['cage'];axis=cage['axis'];samples=cage['samples']
        values=[sample['at'] for sample in samples]
        if values!=sorted(set(values)):raise ValueError('Cage samples must increase')
        for vertex in obj.data.vertices:
            point=GAME_TO_BLENDER.inverted() @ vertex.co;t=point[axis]
            index=max(0,min(len(samples)-2,int(np.searchsorted(values,t))-1))
            a,b=samples[index:index+2];f=max(0,min(1,(t-a['at'])/(b['at']-a['at'])))
            centre=Vector(a['source']).lerp(Vector(b['source']),f)
            target=Vector(a['target']).lerp(Vector(b['target']),f)
            tangent=(Vector(b['target'])-Vector(a['target'])).normalized()
            front=Vector(cage.get('front',[0,0,1]));front=(front-tangent*front.dot(tangent)).normalized()
            side=front.cross(tangent).normalized()
            radial=point-centre
            vertex.co=GAME_TO_BLENDER @ (target+side*radial[cage['side_axis']]*cage['side_scale']+front*radial[cage['front_axis']]*cage['front_scale'])
    if 'remove_inner_shell' in fit:
        shell=fit['remove_inner_shell'];centre=Vector(shell['centre']);axis=shell.get('axis',1)
        bm=bmesh.new();bm.from_mesh(obj.data);bm.normal_update();remove=[]
        for face in bm.faces:
            radial=GAME_TO_BLENDER.inverted() @ face.calc_center_median()-centre;radial[axis]=0
            normal=GAME_TO_BLENDER.inverted() @ face.normal
            if radial.length>1e-6 and normal.dot(radial.normalized())<-.2:remove.append(face)
        bmesh.ops.delete(bm,geom=remove,context='FACES');bm.to_mesh(obj.data);bm.free();obj.data.update()
    # Reviewed joint caps close hollow generated shoulder cups. They share the
    # garment's weight field and budget, with explicit artist-authored bounds.
    if fit.get('joint_caps'):
        obj.data.uv_layers.active.name='SourceUV'
        for cap in fit['joint_caps']:
            bpy.ops.object.select_all(action='DESELECT')
            bpy.ops.mesh.primitive_uv_sphere_add(segments=8,ring_count=4,radius=1,
                location=GAME_TO_BLENDER @ Vector(cap['centre']))
            patch=bpy.context.object;patch.scale=(cap['radii'][0],cap['radii'][2],cap['radii'][1])
            bpy.ops.object.transform_apply(location=False,rotation=False,scale=True)
            patch.data.uv_layers.active.name='SourceUV'
            mat=bpy.data.materials.new('Joint lining');mat.use_nodes=True
            mat.node_tree.nodes['Principled BSDF'].inputs['Base Color'].default_value=(*cap['colour'],1)
            mat.node_tree.nodes['Principled BSDF'].inputs['Roughness'].default_value=.85
            patch.data.materials.append(mat);obj.select_set(True);bpy.context.view_layer.objects.active=obj
            bpy.ops.object.join()
    bpy.ops.object.mode_set(mode='EDIT');bpy.ops.mesh.select_all(action='SELECT');bpy.ops.mesh.remove_doubles(threshold=.0001);bpy.ops.object.mode_set(mode='OBJECT')
    bpy.ops.object.modifier_add(type='TRIANGULATE');bpy.ops.object.modifier_apply(modifier=obj.modifiers[-1].name)
    if len(obj.data.polygons)>LIMITS[slot]:
        mod=obj.modifiers.new('Wearable triangle budget','DECIMATE');mod.ratio=LIMITS[slot]/len(obj.data.polygons)
        bpy.ops.object.modifier_apply(modifier=mod.name)
    bpy.ops.object.modifier_add(type='TRIANGULATE');bpy.ops.object.modifier_apply(modifier=obj.modifiers[-1].name)
    # Imported split normals describe the source orientation. Vertex-space
    # fitting (especially the bent sleeve and rotated boot) invalidates them.
    if obj.data.has_custom_normals:bpy.ops.mesh.customdata_custom_splitnormals_clear()
    obj.data.set_sharp_from_angle(angle=math.radians(60));obj.data.update()
    # Preserve original texture UVs explicitly while baking a packed runtime atlas.
    original=obj.data.uv_layers.active.name
    for mat in obj.data.materials:
        uv=mat.node_tree.nodes.new('ShaderNodeUVMap');uv.uv_map=original
        for node in list(mat.node_tree.nodes):
            if node.type=='TEX_IMAGE' and not node.inputs['Vector'].is_linked:mat.node_tree.links.new(uv.outputs['UV'],node.inputs['Vector'])
    obj.data.uv_layers.new(name='RuntimeAtlas');obj.data.uv_layers.active=obj.data.uv_layers['RuntimeAtlas']
    obj.data.uv_layers['RuntimeAtlas'].active_render=True
    bpy.ops.object.mode_set(mode='EDIT');bpy.ops.mesh.select_all(action='SELECT');bpy.ops.uv.smart_project(island_margin=.025);bpy.ops.object.mode_set(mode='OBJECT')
    out=args.output;out.mkdir(parents=True,exist_ok=True);prefix='worn_'+str(args.type);size=1024 if slot==1 else 512
    for kind in ['albedo','normal','orm']:bake(obj,size,kind,out/(prefix+'_'+kind+'.png'))
    source=rig['vertices'];parts=part_weights(source).argmax(axis=1)
    bind_positions=[];bind_world=[]
    for b in rig['bones']:
        d=b[3:];local=Matrix.LocRotScale(Vector(d[:3]),Quaternion((d[6],*d[3:6])),Vector(d[7:]))
        bind_world.append(bind_world[b[1]] @ local if b[1]>=0 else local);bind_positions.append(bind_world[-1].translation)
    faces=[tuple(int(i) for i in face) for face in rig['indices'] if any(parts[i]==slot for i in face)]
    tree=BVHTree.FromPolygons([Vector(v) for v in source['p']],faces,all_triangles=True)
    vertices=[];indices=[]
    for polygon in obj.data.polygons:
        face=[]
        for loop_id in polygon.loop_indices:
            loop=obj.data.loops[loop_id];vertex=obj.data.vertices[loop.vertex_index]
            point=GAME_TO_BLENDER.inverted() @ vertex.co;normal=(GAME_TO_BLENDER.inverted() @ obj.data.corner_normals[loop_id].vector).normalized()
            closest,_,face_id,distance=tree.find_nearest(point)
            if closest is None or distance>fit.get('maximum_skin_distance',.2):raise ValueError('Garment is too far from its body part; review fit')
            ids=faces[face_id];a,b,c=[source['p'][i].astype(float) for i in ids]
            matrix=np.column_stack((b-a,c-a));u,v=np.linalg.lstsq(matrix,np.array(closest)-a,rcond=None)[0]
            bary=np.clip([1-u-v,u,v],0,1);bary/=sum(bary)
            weights=np.zeros(24)
            for i,factor in zip(ids,bary):
                for j,w in zip(source['j'][i],source['w'][i]):weights[j]+=factor*w
            if 'allowed_joints' in fit:
                allowed=fit['allowed_joints'];weights[[j for j in range(24) if j not in allowed]]=0
                if weights.sum()<1e-8:
                    weights[min(allowed,key=lambda j:(point-bind_positions[j]).length_squared)]=1
            if 'weight_slices' in fit:
                # Inner and outer cloth surfaces must share a continuous field;
                # independent nearest-body samples can fold them through each other.
                slices=fit['weight_slices'];axis=fit.get('weight_axis',1)
                if len(slices)<2 or any(a['at']>=b['at'] for a,b in zip(slices,slices[1:])):
                    raise ValueError('Weight slices must have strictly increasing positions')
                left=next((i for i in range(len(slices)-1) if point[axis]<=slices[i+1]['at']),len(slices)-2)
                a,b=slices[left:left+2];fraction=np.clip((point[axis]-a['at'])/(b['at']-a['at']),0,1)
                weights[:]=0
                for sample,factor in [(a,1-fraction),(b,fraction)]:
                    joint=sample['joint']
                    if not 0<=joint<24:raise ValueError('Invalid weight slice joint')
                    weights[joint]+=factor
            if 'hem_blend' in fit:
                hem=fit['hem_blend']
                if hem['top']<=hem['bottom'] or hem['centre_width']<=0:raise ValueError('Invalid hem blend bounds')
                amount=np.clip((hem['top']-point.y)/(hem['top']-hem['bottom']),0,1)
                left=np.clip(.5+point.x/hem['centre_width'],0,1)
                weights*=1-amount;weights[1]+=amount*left;weights[5]+=amount*(1-left)
            joints=np.argsort(weights)[-4:][::-1];w=weights[joints];w/=sum(w)
            uv=obj.data.uv_layers.active.data[loop_id].uv
            vertices.append((tuple(point),tuple(normal),(float(uv.x),float(1-uv.y)),tuple(joints),tuple(w)));face.append(len(vertices)-1)
        indices.append(face)
    array=np.array(vertices,dtype=VERTEX);triangles=np.array(indices,dtype='<u4')
    texture=(out/(prefix+'_albedo.png')).read_bytes();write(out/(prefix+'.yms'),array,triangles,rig,texture)
    mesh=dict(vertices=array,indices=triangles,texture=texture)
    coverage=bytearray(surface_coverage(mesh,rig))
    for triangle in fit.get('hide_body_triangles',[]):
        if not 0<=triangle<len(coverage):raise ValueError('Invalid authored coverage triangle')
        coverage[triangle]=1
    (out/(prefix+'.coverage')).write_bytes(coverage)
    write_ground(out/('dropped_'+str(args.type)+'.yms'),mesh)
    bind_review_rig(obj,rig,array)
    bpy.ops.wm.save_as_mainfile(filepath=str((out/(prefix+'.blend')).resolve()))
    report=validate_bundle(out/(prefix+'.yms'),slot);report.update(source_sha256=hashlib.sha256(args.source.read_bytes()).hexdigest(),fit=fit,texture_limit=size,visual_review='pending',source=str(args.source))
    (out/(prefix+'.json')).write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report,indent=2))

if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--source',type=Path);p.add_argument('--type',type=int);p.add_argument('--transform',type=Path);p.add_argument('--output',required=True,type=Path);p.add_argument('--batch',type=Path)
    args=p.parse_args(sys.argv[sys.argv.index('--')+1:])
    if args.batch:
        if args.source or args.type or args.transform:p.error('Use either --batch or single-source arguments')
        for row in json.loads(args.batch.read_text()):
            main(argparse.Namespace(source=Path(row['source']),type=int(row['type']),transform=Path(row['transform']),output=args.output))
    else:
        if not args.source or not args.type or not args.transform:p.error('--source, --type and --transform are required without --batch')
        main(args)
