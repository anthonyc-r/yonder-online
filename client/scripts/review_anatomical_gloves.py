#!/usr/bin/env python3
"""Render actual exported glove bundles in hand-following canonical poses."""
import argparse,json,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import bpy,numpy as np
from mathutils import Matrix,Vector
from wearable_assets import read
from render_item_icons import material
from review_wearables import review_tracks,joint_local
from build_fitted_equipment import source_region
from wardrobe_gloves import hand_frame

def main(args):
    rig=read(args.avatar);profile=json.loads(args.profile.read_text());tracks=review_tracks(rig)
    local=[joint_local(b) for b in rig['bones']];bind=[]
    for i,bone in enumerate(rig['bones']):bind.append(bind[bone[1]]@local[i] if bone[1]>=0 else local[i])
    inverse=[m.inverted() for m in bind];args.output.mkdir(parents=True,exist_ok=True);cases=[]
    for item in args.types:
        region='left_hand' if (item-242)%10==4 else 'right_hand';bone=15 if region=='left_hand' else 19
        source,_,faces,_=source_region(rig,profile['regions'][region]);origin,basis=hand_frame(source,faces,region)
        glove=read(args.assets/f'worn_{item}.yms');vertices=glove['vertices'];indices=glove['indices']
        for clip in args.clips:
            duration,channels=tracks[clip]
            for phase in args.phases:
                world=[]
                for i,b in enumerate(rig['bones']):
                    m=joint_local(b,channels.get(i),phase*duration);world.append(world[b[1]]@m if b[1]>=0 else m)
                skin=np.array([m@inv for m,inv in zip(world,inverse)])
                posed=np.zeros((len(vertices),4));rest=np.c_[vertices['p'],np.ones(len(vertices))]
                for k in range(4):posed+=np.einsum('nab,nb->na',skin[vertices['j'][:,k]],rest)*vertices['w'][:,k,None]
                normals=np.zeros((len(vertices),3))
                for k in range(4):normals+=np.einsum('nab,nb->na',skin[vertices['j'][:,k],:3,:3],vertices['n'])*vertices['w'][:,k,None]
                normals/=np.maximum(np.linalg.norm(normals,axis=1)[:,None],1e-8)
                bpy.ops.object.select_all(action='SELECT');bpy.ops.object.delete(use_global=False)
                mesh=bpy.data.meshes.new('Posed glove');mesh.from_pydata([(p[0],-p[2],p[1]) for p in posed],[],indices.tolist());mesh.update()
                obj=bpy.data.objects.new('Actual runtime glove',mesh);bpy.context.collection.objects.link(obj)
                for f in mesh.polygons:f.use_smooth=True
                mesh.normals_split_custom_set_from_vertices([(n[0],-n[2],n[1]) for n in normals])
                uv=mesh.uv_layers.new()
                for loop in mesh.loops:u,v=vertices['uv'][loop.vertex_index];uv.data[loop.index].uv=(u,1-v)
                if args.clay:
                    mat=bpy.data.materials.new('Review clay');mat.diffuse_color=(.28,.33,.4,1)
                else:mat=material(dict(normal=f'worn_{item}_normal.png',orm=f'worn_{item}_orm.png',metallic=1,roughness=1,normal_scale=1,normal_flip_y=True),args.assets,args.assets/f'worn_{item}_albedo.png')
                mesh.materials.append(mat)
                convert=np.array([[1,0,0],[0,0,-1],[0,1,0]])
                oriented=convert@skin[bone,:3,:3]@basis
                pts=posed[:,:3]@convert.T;centre=Vector((pts.min(0)+pts.max(0))/2)
                for pos,energy in [((2,-3,4),260),((-3,-2,2),180),((0,3,3),220)]:
                    bpy.ops.object.light_add(type='AREA',location=centre+Vector(pos));bpy.context.object.data.energy=energy;bpy.context.object.data.size=3
                scene=bpy.context.scene;scene.render.engine='CYCLES';scene.cycles.samples=24;scene.render.threads_mode='FIXED';scene.render.threads=4
                scene.render.resolution_x=600;scene.render.resolution_y=800;scene.render.resolution_percentage=100;scene.world.color=(.25,.25,.25)
                bpy.ops.object.camera_add();cam=bpy.context.object;cam.data.type='ORTHO';scene.camera=cam
                for view in args.views:
                    direction=oriented[:,2]*(1 if view=='dorsal' else -1) if view!='side' else oriented[:,0]
                    direction/=np.linalg.norm(direction);up=-oriented[:,1];up-=direction*up.dot(direction);up/=np.linalg.norm(up);right=np.cross(up,direction)
                    cam.location=centre+Vector(direction);cam.rotation_euler=Matrix(np.array([right,up,direction]).T.tolist()).to_euler()
                    width=np.ptp(pts@right);height=np.ptp(pts@up);cam.data.ortho_scale=max(height,width*4/3)*1.16
                    capture=f'{item}-{clip}-{round(phase*100):02d}-{view}.png';scene.render.filepath=str(args.output/capture);bpy.ops.render.render(write_still=True)
                    cases.append(dict(type=item,clip=clip,phase=phase,view=view,capture=capture))
    (args.output/'review.json').write_text(json.dumps(dict(cases=cases),indent=2)+'\n')

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    for name in ['avatar','profile','assets','output']:p.add_argument('--'+name,type=Path,required=True)
    p.add_argument('--types',type=int,nargs='+',required=True);p.add_argument('--clips',nargs='+',default=['idle','walk','run','attack','craft','swim'])
    p.add_argument('--phases',type=float,nargs='+',default=[.5]);p.add_argument('--views',nargs='+',choices=['dorsal','palm','side'],default=['dorsal','palm','side']);p.add_argument('--clay',action='store_true')
    main(p.parse_args(sys.argv[sys.argv.index('--')+1:]))
