"""Close-up rendered fit checks of runtime headwear through canonical clips."""
import argparse,json,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import bpy,numpy as np
from mathutils import Vector
from wearable_assets import read,validate_bundle
from test_fitted_equipment import poses,skin
from render_item_icons import material


def main(args):
    args.output.mkdir(parents=True,exist_ok=True);rig=read(args.avatar)
    covered=np.frombuffer((args.assets/f'worn_{args.type}.coverage').read_bytes(),dtype='u1')>0
    bpy.ops.object.select_all(action='SELECT');bpy.ops.object.delete(use_global=False)
    records=[]
    for name,r,faces in [('body',rig,rig['indices'][~covered]),('headwear',read(args.assets/f'worn_{args.type}.yms'),None)]:
        if faces is None:faces=r['indices']
        v=r['vertices'];mesh=bpy.data.meshes.new(name);mesh.from_pydata([(p[0],-p[2],p[1]) for p in v['p']],[],faces.tolist());mesh.update()
        obj=bpy.data.objects.new(name,mesh);bpy.context.collection.objects.link(obj)
        if args.garment_only and name=='body':obj.hide_render=True
        for poly in mesh.polygons:poly.use_smooth=True
        uv=mesh.uv_layers.new()
        for loop in mesh.loops:u,z=v['uv'][loop.vertex_index];uv.data[loop.index].uv=(u,1-z)
        prefix='player' if name=='body' else f'worn_{args.type}';folder=args.avatar.parent if name=='body' else args.assets
        mat=material(dict(normal=prefix+'_normal.png',orm=prefix+'_orm.png',metallic=1,roughness=1,normal_scale=1,normal_flip_y=True),folder,folder/(prefix+'_albedo.png'));mesh.materials.append(mat)
        dense=np.zeros((len(v),24))
        for k in range(4):np.add.at(dense,(np.arange(len(v)),v['j'][:,k]),v['w'][:,k])
        records.append((obj,r,dense))
    scene=bpy.context.scene;scene.render.engine='CYCLES';scene.cycles.samples=16;scene.cycles.use_denoising=True
    scene.render.threads_mode='FIXED';scene.render.threads=4;scene.render.resolution_x=scene.render.resolution_y=800;scene.render.resolution_percentage=100
    scene.world=bpy.data.worlds.new('Neutral headwear studio');scene.world.use_nodes=True;scene.world.node_tree.nodes['Background'].inputs[0].default_value=(.28,.28,.28,1)
    for loc,energy in [((2,-3,4),250),((-3,-1,2),180),((0,3,3),300)]:
        bpy.ops.object.light_add(type='AREA',location=loc);bpy.context.object.data.energy=energy;bpy.context.object.data.size=3
    bpy.ops.object.camera_add();camera=bpy.context.object;camera.data.type='ORTHO';scene.camera=camera;camera.data.ortho_scale=.48
    targets=[]
    for clip in args.clips:
        duration=dict(rig['clips'])[clip]
        for fraction in ([.5] if clip=='idle' else args.fractions):targets.append((clip,duration*fraction,int(fraction*100)))
    sampled=list(poses(rig));cases=[]
    for clip,time,percent in targets:
        _,at,matrices=min((p for p in sampled if p[0]==clip),key=lambda row:abs(row[1]-time))
        centres=[]
        for obj,r,w in records:
            v=r['vertices'];p=skin(v['p'],w,matrices);m=np.einsum('nj,jab->nab',w,matrices[:,:3,:3]);n=np.einsum('nij,nj->ni',m,v['n']);n/=np.maximum(np.linalg.norm(n,axis=1)[:,None],1e-12)
            converted=p[:,[0,2,1]]*np.array([1,-1,1]);obj.data.vertices.foreach_set('co',converted.ravel());obj.data.update();obj.data.normals_split_custom_set_from_vertices((n[:,[0,2,1]]*np.array([1,-1,1])).tolist())
            if obj.name=='headwear':centre=(converted.min(0)+converted.max(0))/2;centres.append(centre)
        centre=Vector(centres[0]);centre.z-=.015
        for view,direction in [('front',(0,-1,0)),('left',(1,-.12,0)),('back',(0,1,0))]:
            if view=='back' and clip!='idle':continue
            d=Vector(direction).normalized();camera.location=centre+d*4;camera.rotation_euler=(-d).to_track_quat('-Z','Y').to_euler()
            name=f'{clip}-{percent}-{view}.png';scene.render.filepath=str(args.output/name);bpy.ops.render.render(write_still=True);cases.append(dict(clip=clip,time=at,view=view,file=name,status='pending'))
    (args.output/'review.json').write_text(json.dumps(dict(type=args.type,asset=validate_bundle(args.assets/f'worn_{args.type}.yms',0,args.avatar),cases=cases),indent=2)+'\n')
    bpy.ops.wm.save_as_mainfile(filepath=str((args.output/'headwear-review.blend').resolve()),compress=True)

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    for key in ['avatar','assets','output']:p.add_argument('--'+key,type=Path,required=True)
    p.add_argument('--garment-only',action='store_true');p.add_argument('--type',type=int,required=True);p.add_argument('--clips',nargs='+',default=['idle','run','attack','swim'])
    p.add_argument('--fractions',type=float,nargs='+',default=[.1,.5,.9])
    main(p.parse_args(sys.argv[sys.argv.index('--')+1:]))
