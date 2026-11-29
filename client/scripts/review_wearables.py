#!/usr/bin/env python3
"""Review a fitted outfit in one Blender session, tracking each animated pose.

blender -b --python client/scripts/review_wearables.py -- --rig worn_243.blend \
  --assets /art/runtime --types 243 264 265 276 277 290 291 --output /art/review
"""
import argparse,hashlib,json,struct,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import bpy,numpy as np
from mathutils import Vector, Matrix, Quaternion
from wearable_assets import ROOT,read,validate_bundle
from render_item_icons import material
from fit_wearable import GAME_TO_BLENDER

def review_tracks(rig):
    data=rig['animations'];offset=0;result={}
    for name,duration in rig['clips']:
        _,_,count=struct.unpack_from('<32sfI',data,offset);offset+=40;joints={}
        for _ in range(count):
            bone,_,keys=struct.unpack_from('<HHI',data,offset);offset+=8
            joints[bone]=np.frombuffer(data,dtype='<f4',count=keys*11,offset=offset).reshape(-1,11);offset+=keys*44
        result[name]=(duration,joints)
    return result

def joint_local(bone,keys=None,time=0):
    b=bone[3:];delta=np.array([0,0,0,0,0,0,1,1,1,1],dtype=float)
    if keys is not None:
        right=min(len(keys)-1,int(np.searchsorted(keys[:,0],time,side='right')));left=max(0,right-1)
        a,z=keys[left],keys[right];f=np.clip((time-a[0])/(z[0]-a[0]),0,1) if z[0]>a[0] else 0
        delta=(1-f)*a[1:]+f*z[1:]
        q=Quaternion((a[7],*a[4:7])).slerp(Quaternion((z[7],*z[4:7])),float(f));delta[3:7]=[q.x,q.y,q.z,q.w]
    return Matrix.LocRotScale(Vector(b[:3])+Vector(delta[:3]),Quaternion((b[6],*b[3:6]))@Quaternion((delta[6],*delta[3:6])),Vector(np.array(b[7:])*delta[7:]))

def main(args):
    folder=args.assets.resolve();out=args.output.resolve();out.mkdir(parents=True,exist_ok=True)
    avatar=args.avatar or ROOT/'assets/player.yms'
    rig=read(avatar);covered=np.zeros(len(rig['indices']),dtype=bool);hashes={}
    for i in args.types:
        report=validate_bundle(folder/f'worn_{i}.yms',(i-242)%10,avatar);hashes.update(report['artifacts'])
        covered|=np.frombuffer((folder/f'worn_{i}.coverage').read_bytes(),dtype='u1')>0
    bpy.ops.wm.open_mainfile(filepath=str(args.rig.resolve()));arm=bpy.data.objects['Player rig'];arm.data.pose_position='POSE'
    for obj in list(bpy.data.objects):
        if obj!=arm:bpy.data.objects.remove(obj,do_unlink=True)
    names=[b[0].split(b'\0')[0].decode() for b in rig['bones']]
    # Review the actual runtime file, even after animation-only corrections.
    # A saved garment .blend may contain older baked actions or Bezier curves.
    arm.animation_data_clear()
    clip_tracks=review_tracks(rig)
    if getattr(args,'local_pose',None):
        rows=json.loads(args.local_pose.read_text());joints={}
        if len(rows)!=len(rig['bones']):raise ValueError('Local pose has a different joint count')
        for i,(row,bone) in enumerate(zip(rows,rig['bones'])):
            b=bone[3:];q=Quaternion((b[6],*b[3:6])).inverted()@Quaternion((row[6],*row[3:6]))
            delta=[row[k]-b[k] for k in range(3)]+[q.x,q.y,q.z,q.w]+[row[7+k]/b[7+k] for k in range(3)]
            joints[i]=np.array([[0]+delta])
        clip_tracks['sit']=(1.,joints)
    local_binds=[joint_local(b) for b in rig['bones']];binds=[]
    for i,b in enumerate(rig['bones']):binds.append(binds[b[1]]@local_binds[i] if b[1]>=0 else local_binds[i])
    conversion=GAME_TO_BLENDER.to_4x4();inverse=conversion.inverted()
    for i,name in enumerate(names):
        if not np.allclose(np.array(arm.data.bones[name].matrix_local),np.array(conversion@Matrix(binds[i])@inverse),atol=2e-4):
            raise ValueError('Review rig has a different bind skeleton: '+name)
    body_texture=out/'body-reference.png';body_texture.write_bytes(rig['texture'])
    for name,path in [('body',avatar)]+[(f'worn_{i}',folder/f'worn_{i}.yms') for i in args.types]:
        r=read(path);v=r['vertices'];indices=r['indices'][~covered] if name=='body' else r['indices']
        # Runtime exports split vertices at every triangle/UV island. Rejoin
        # identical surface vertices for Blender's armature-normal evaluation;
        # otherwise it produces flat facets absent from runtime skinning.
        lookup={};used=[];remap=[]
        for i,row in enumerate(v):
            key=tuple(row[field].tobytes() for field in ['p','n','j','w'])
            if key not in lookup:lookup[key]=len(used);used.append(i)
            remap.append(lookup[key])
        original=v;v=v[used];source_loops=indices.ravel();indices=np.array(remap)[indices]
        mesh=bpy.data.meshes.new(name);mesh.from_pydata([(p[0],-p[2],p[1]) for p in v['p']],[],indices.tolist());mesh.update()
        obj=bpy.data.objects.new(name,mesh);bpy.context.collection.objects.link(obj)
        for polygon in mesh.polygons:polygon.use_smooth=True
        mesh.normals_split_custom_set_from_vertices([(n[0],-n[2],n[1]) for n in v['n']])
        uv=mesh.uv_layers.new()
        for loop in mesh.loops:u,w=original['uv'][source_loops[loop.index]];uv.data[loop.index].uv=(u,1-w)
        for i,joint in enumerate(names):
            group=obj.vertex_groups.new(name=joint)
            for vertex in range(len(v)):
                weight=sum(w for j,w in zip(v['j'][vertex],v['w'][vertex]) if j==i)
                if weight>0:group.add([vertex],float(weight),'REPLACE')
        mod=obj.modifiers.new('Canonical skin','ARMATURE');mod.object=arm
        if name=='body':
            mat=bpy.data.materials.new('Body');mat.use_nodes=True;tex=mat.node_tree.nodes.new('ShaderNodeTexImage');tex.image=bpy.data.images.load(str(body_texture))
            mat.node_tree.links.new(tex.outputs['Color'],mat.node_tree.nodes.get('Principled BSDF').inputs['Base Color'])
        else:mat=material(dict(normal=name+'_normal.png',orm=name+'_orm.png',metallic=1,roughness=1,normal_scale=1,normal_flip_y=True),folder,folder/(name+'_albedo.png'))
        mesh.materials.append(mat)
    scene=bpy.context.scene;scene.render.engine='CYCLES';scene.cycles.samples=16
    if scene.world is None:scene.world=bpy.data.worlds.new('Review studio')
    scene.world.color=(.3,.3,.3)
    scene.render.resolution_x=700;scene.render.resolution_y=1000;scene.render.resolution_percentage=100
    for pos in [(2,-4,4),(-3,-2,2),(0,3,3)]:
        bpy.ops.object.light_add(type='AREA',location=pos);bpy.context.object.data.energy=150;bpy.context.object.data.size=4
    bpy.ops.object.camera_add();cam=bpy.context.object;cam.data.type='ORTHO';scene.camera=cam;cases=[]
    views={'front':(0,-1,0),'back':(0,1,0),'left':(1,-.1,0),'right':(-1,-.1,0)}
    for clip in args.clips or [name for name,_ in rig['clips']]:
        duration,channels=clip_tracks[clip]
        for fraction in getattr(args,'fractions',[.1,.5,.9]):
            time=duration*fraction
            for i,name in enumerate(names):
                local=joint_local(rig['bones'][i],channels.get(i),time)
                arm.pose.bones[name].matrix_basis=(conversion@Matrix(local_binds[i])@inverse).inverted()@(conversion@Matrix(local)@inverse)
            bpy.context.view_layer.update()
            graph=bpy.context.evaluated_depsgraph_get();points=[]
            for obj in scene.objects:
                if obj.type=='MESH':
                    evaluated=obj.evaluated_get(graph);points.extend(evaluated.matrix_world @ Vector(corner) for corner in evaluated.bound_box)
            centre=(Vector(np.min(points,axis=0))+Vector(np.max(points,axis=0)))/2
            for key in args.views:
                direction=Vector(views[key]).normalized();cam.location=centre+direction*5
                cam.rotation_euler=(-direction).to_track_quat('-Z','Y').to_euler()
                right=cam.rotation_euler.to_matrix() @ Vector((1,0,0));up=cam.rotation_euler.to_matrix() @ Vector((0,1,0))
                width=np.ptp([p.dot(right) for p in points]);height=np.ptp([p.dot(up) for p in points])
                cam.data.ortho_scale=max(height,width*1000/700)*1.12
                name=f'{clip}-{int(fraction*100)}-{key}.png';scene.render.filepath=str(out/name);bpy.ops.render.render(write_still=True)
                cases.append(dict(clip=clip,time=duration*fraction,view=key,capture=name,visual_review='pending'))
    (out/'review.json').write_text(json.dumps(dict(types=args.types,avatar_sha256=hashlib.sha256(avatar.read_bytes()).hexdigest(),assets=hashes,cases=cases),indent=2)+'\n')
    bpy.ops.wm.save_as_mainfile(filepath=str(out/'outfit-review.blend'))

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--rig',required=True,type=Path);p.add_argument('--assets',required=True,type=Path)
    p.add_argument('--avatar',type=Path,help='Replacement avatar with the canonical skeleton and matching coverage profile')
    p.add_argument('--types',nargs='*',type=int,default=[],help='Omit for a base-body deformation review');p.add_argument('--output',required=True,type=Path);p.add_argument('--clips',nargs='+')
    p.add_argument('--views',nargs='+',choices=['front','back','left','right'],default=['front','back','left','right'])
    p.add_argument('--fractions',nargs='+',type=float,default=[.1,.5,.9]);p.add_argument('--local-pose',type=Path,help='Runtime local joint transforms to add a sit review pose')
    main(p.parse_args(sys.argv[sys.argv.index('--')+1:]))
