"""Measured sewn coifs and skullcaps for the canonical avatar.

Dedicated source generator: no model generation calls and no body modification.
The cloth shell, bound opening, panel seams and chin ties are actual geometry.
Only hair triangles are hidden. Every point follows Head, except the bottom of
mail's nape drape, which blends to neck to avoid rotating a collar rigidly.
"""
import argparse,hashlib,json,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import bpy,numpy as np
from mathutils import Vector
from mathutils.bvhtree import BVHTree
from fit_wearable import GAME_TO_BLENDER,bake,bind_review_rig
from wardrobe_shapes import head_measurements
from wearable_assets import VERTEX,LIMITS,read,write,write_ground,validate_bundle

STYLES={
 'linen_coif':dict(kind='linen',segments=40,rings=12,thickness=.0016,puff=.0018,side=2.55,back=2.55,drop=.014,seams=4,ties=True),
 'padded_arming_coif':dict(kind='quilt',segments=40,rings=14,thickness=.004,puff=.004,side=2.62,back=2.65,drop=.020,seams=2,ties=True),
 'leather_skullcap':dict(kind='leather',segments=32,rings=10,thickness=.0028,puff=.0012,side=1.95,back=2.12,drop=0.,seams=6,ties=False),
 'mail_coif':dict(kind='mail',segments=32,rings=11,thickness=.002,puff=0.,side=2.62,back=2.70,drop=.066,seams=0,ties=False),
}


def dimensions(rig,region,style):
    cfg=STYLES[style];lo,hi=head_measurements(rig,region);span=hi-lo
    centre=np.array([(lo[0]+hi[0])/2,hi[1]-span[1]*.365,(lo[2]+hi[2])/2])
    radius=span*np.array([.510,.375,.510]);radius+=cfg['thickness']
    if cfg['kind']=='leather':radius-=.002
    return lo,hi,centre,radius


def edge(theta,cfg):
    side=np.clip((1-np.cos(theta))/.8,0,1)
    rear=np.clip((-np.cos(theta)-.15)/.85,0,1)
    return 1.32+(cfg['side']-1.32)*side+(cfg['back']-cfg['side'])*rear,side


def intended_hair_coverage(rig,region,style,design=None):
    """Exact conservative hair-only subset behind the fitted cloth shell.

    Require every source triangle vertex to be occluded locally. Preserve
    front-visible candidate hair, including native beard and sideburn geometry.
    """
    from source_coif_headwear import source_hair_coverage
    p,_,f,_=geometry(rig,region,style,design)
    return source_hair_coverage(rig,region,p,f)


def geometry(rig,region,style,design=None):
    if design and design.get('headwear_source'):
        from source_coif_headwear import source_geometry
        return source_geometry(design,rig,region)
    cfg=STYLES[style];lo,hi,centre,radius=dimensions(rig,region,style);span=hi-lo
    points=[];weights=[];faces=[];materials=[]
    def bind(point):
        w=np.zeros(24);w[21]=1
        if cfg['kind']=='mail':
            neck=np.clip((lo[1]+.095-point[1])/.11,0,.25);w[20]=neck;w[21]-=neck
        return w
    def vertex(p):points.append(np.array(p));weights.append(bind(p));return len(points)-1
    def tri(a,b,c,material=0):faces.append((a,b,c));materials.append(material)
    def quad(a,b,c,d,material=0):tri(a,b,c,material);tri(a,c,d,material)
    def surface(theta,t):
        # Keep a clear brow, extend down over the ears and follow the nape.
        end,side=edge(theta,cfg)
        phi=end*t
        taper=.10 if cfg['kind']=='mail' else .27
        radial=np.sin(phi) if phi<=np.pi/2 else 1-taper*(phi-np.pi/2)/(end-np.pi/2)
        direction=np.array([np.sin(theta),0,np.cos(theta)])
        p=centre+np.array([radius[0]*radial*np.sin(theta),radius[1]*np.cos(phi),radius[2]*radial*np.cos(theta)])
        tail=np.clip((t-.65)/.35,0,1)**1.5*side
        p[1]-=cfg['drop']*tail
        if cfg['kind']=='mail':
            p+=direction*.009*tail
        # The cloth sits in sewn panels, with modest fullness between seams.
        panel=np.sin(theta*3)**2*np.sin(np.pi*t)**1.4
        p+=direction*cfg['puff']*panel
        if cfg['kind'] in ('linen','quilt'):
            # Gentle folds fan away from the bound edge. Their phase varies
            # across the cap so cloth does not read as an extruded helmet bowl.
            envelope=np.sin(np.pi*t)**.7
            fold=(np.sin(theta*9+.7*np.cos(t*6))+.35*np.sin(theta*13+t*5))
            p+=direction*.0015*fold*envelope*(.35+.65*t)
            p[1]+=.0014*np.sin(theta*7+.5)*envelope
            if cfg['kind']=='quilt':
                # Real raised padding between intersecting stitch channels.
                quilt=np.sin(theta*5+phi*6)**2*np.sin(theta*5-phi*6)**2
                p+=direction*.003*quilt*envelope
        return p
    seg=cfg['segments'];rings=cfg['rings'];outer=[vertex(surface(0,0))]
    for row in range(1,rings+1):
        for col in range(seg):outer.append(vertex(surface(col*2*np.pi/seg,row/rings)))
    outer_faces=[]
    for col in range(seg):outer_faces.append([outer[0],outer[1+col],outer[1+(col+1)%seg]])
    for row in range(rings-1):
        for col in range(seg):
            a=1+row*seg+col;b=1+row*seg+(col+1)%seg;c=a+seg;d=b+seg
            outer_faces.extend([[a,c,b],[b,c,d]])
    # Set outward winding from the measured skull centre, then build an inner
    # cloth surface and a sewn edge return. Dropped pieces remain truly hollow.
    normals=np.zeros((len(points),3))
    for face in outer_faces:
        a,b,c=face;n=np.cross(points[b]-points[a],points[c]-points[a])
        if np.dot(n,np.mean([points[a],points[b],points[c]],axis=0)-centre)<0:face[1],face[2]=face[2],face[1];n=-n
        for i in face:normals[i]+=n
    normals/=np.maximum(np.linalg.norm(normals,axis=1)[:,None],1e-12)
    # Coarser lining keeps the visible cloth budget in the outer surface.
    # It is a complete hollow return, not a solid cap or a duplicated dome.
    inner_rings=rings if cfg['kind'] in ('mail','leather') else 4
    inner=[]
    for row in range(inner_rings+1):
        for col in range(seg if row else 1):
            q=surface(col*2*np.pi/seg,row/inner_rings)
            normal=q-centre;normal/=max(np.linalg.norm(normal),1e-8)
            inner.append(vertex(q-normal*(cfg['thickness']+(.004 if row<inner_rings else 0))))
            if inner_rings==rings:
                weights[inner[-1]]=weights[outer[0 if not row else 1+(row-1)*seg+col]].copy()
    for a,b,c in outer_faces:tri(a,b,c)
    for col in range(seg):tri(inner[0],inner[1+(col+1)%seg],inner[1+col],1)
    for row in range(inner_rings-1):
        for col in range(seg):
            a=1+row*seg+col;b=1+row*seg+(col+1)%seg;c=a+seg;d=b+seg
            tri(inner[a],inner[b],inner[c],1);tri(inner[b],inner[d],inner[c],1)
    border=list(range(1+(rings-1)*seg,1+rings*seg))
    lining=[inner[1+(inner_rings-1)*seg+col] for col in range(seg)]
    for i in range(seg):
        j=(i+1)%seg;quad(border[i],lining[i],lining[j],border[j],1)

    def tube(path,radius_,sides=3,closed=False,material=1):
        start=len(points);path=np.array(path)
        for i,p in enumerate(path):
            prev=path[(i-1)%len(path)] if closed or i else path[i]
            nxt=path[(i+1)%len(path)] if closed or i<len(path)-1 else path[i]
            tangent=nxt-prev;tangent/=np.linalg.norm(tangent)
            normal=p-centre;normal-=tangent*np.dot(normal,tangent)
            if np.linalg.norm(normal)<1e-8:normal=np.cross(tangent,[0,1,0])
            normal/=np.linalg.norm(normal);other=np.cross(tangent,normal)
            for side in range(sides):
                a,b=radius_ if isinstance(radius_,tuple) else (radius_,radius_)
                angle=side*2*np.pi/sides;vertex(p+a*np.cos(angle)*normal+b*np.sin(angle)*other)
        for i in range(len(path) if closed else len(path)-1):
            for side in range(sides):
                a=start+i*sides+side;b=start+i*sides+(side+1)%sides
                c=start+((i+1)%len(path))*sides+(side+1)%sides;d=start+((i+1)%len(path))*sides+side
                quad(a,b,c,d,material)
        if not closed:
            for side in range(1,sides-1):tri(start,start+side+1,start+side,material)
            end=start+(len(path)-1)*sides
            for side in range(1,sides-1):tri(end,end+side,end+side+1,material)

    if cfg['kind']!='mail':
        outer_bvh=BVHTree.FromPolygons([Vector(p) for p in points],outer_faces,all_triangles=True)
        rim=[surface(col*2*np.pi/seg,1) for col in range(seg)]
        tube(rim,.0025 if cfg['kind']!='quilt' else .0032,4,True,1)
        # Raised flat-felled crown seams, each ending in the bound opening.
        for seam in range(cfg['seams']):
            theta=(seam+.5)*2*np.pi/cfg['seams']
            path=[]
            for t in np.linspace(.018,.988,13 if cfg['kind']=='leather' else 14):
                p=surface(theta,t);nearest,normal,_,_=outer_bvh.find_nearest(Vector(p))
                if normal.dot(nearest-Vector(centre))<0:normal=-normal
                path.append(np.array(nearest+normal*.0011))
            tube(path,.00065 if cfg['kind']!='quilt' else .0008,3,False,2)
    if cfg['ties']:
        # Ties follow the head under the jaw. Two tails keep the coif's shape
        # visibly distinct from a helmet bowl even before textures are applied.
        knot=np.array([centre[0],lo[1]+.014,centre[2]+span[2]*.42])
        for sign in [-1,1]:
            attach=surface(sign*np.pi*.38,1)
            path=[attach,attach*.55+knot*.45+np.array([sign*.007,0,.006]),knot+np.array([sign*.004,0,0]),knot+np.array([sign*.012,-.027,.004])]
            tube(path,(.0012,.004),4,False,1)
        tube([knot+np.array([-.006,0,0]),knot+np.array([0,.003,.002]),knot+np.array([.006,0,0])],.0035,4,False,1)
    from source_coif_headwear import fit_hair_envelope
    fitted=fit_hair_envelope(np.array(points),rig,region)
    return fitted,np.array(weights),np.array(faces),np.array(materials)


def material(kind,detail=False,thread=False):
    mat=bpy.data.materials.new(kind+('_thread' if thread else '_binding' if detail else ''));mat.use_nodes=True
    n=mat.node_tree.nodes;l=mat.node_tree.links;bsdf=n.get('Principled BSDF')
    palettes={'linen':((.41,.36,.28),(.33,.28,.21)), 'quilt':((.20,.038,.030),(.11,.025,.020)),
              'leather':((.14,.062,.028),(.072,.032,.015)), 'mail':((.34,.37,.40),(.08,.095,.11))}
    light,dark=palettes[kind]
    if thread:light=tuple(x*1.1 for x in light);dark=tuple(x*.88 for x in light)
    elif detail:light=tuple(x*.86 for x in light);dark=tuple(x*.88 for x in light)
    coord=n.new('ShaderNodeTexCoord');noise=n.new('ShaderNodeTexNoise');noise.inputs['Scale'].default_value=430 if kind!='leather' else 260
    noise.inputs['Detail'].default_value=2;l.new(coord.outputs['Object'],noise.inputs['Vector'])
    mix=n.new('ShaderNodeMixRGB');mix.inputs[1].default_value=(*dark,1);mix.inputs[2].default_value=(*light,1);l.new(noise.outputs['Fac'],mix.inputs[0]);l.new(mix.outputs[0],bsdf.inputs['Base Color'])
    bsdf.inputs['Roughness'].default_value={'linen':.86,'quilt':.86,'leather':.67,'mail':.46}[kind];bsdf.inputs['Metallic'].default_value=.86 if kind=='mail' else 0
    height=noise.outputs['Fac'];distance=.00045
    if kind in ['mail','quilt'] and not detail and not thread:
        def math(op,a,b=None):
            q=n.new('ShaderNodeMath');q.operation=op
            for i,x in enumerate([a,b] if b is not None else [a]):
                if isinstance(x,(float,int)):q.inputs[i].default_value=x
                else:l.new(x,q.inputs[i])
            return q.outputs[0]
        uv=n.new('ShaderNodeSeparateXYZ');l.new(coord.outputs['Object'],uv.inputs[0]);x,y,z=uv.outputs
        if kind=='quilt':
            geom=n.new('ShaderNodeNewGeometry');sep=n.new('ShaderNodeSeparateXYZ');l.new(geom.outputs['Normal'],sep.inputs[0])
            powers=[math('POWER',math('ABSOLUTE',axis),4) for axis in sep.outputs]
            total=math('ADD',math('ADD',powers[0],powers[1]),powers[2])
            heights=[];grooves=[]
            for (u,v),power in zip([(y,z),(x,z),(x,y)],powers):
                a=math('ABSOLUTE',math('SINE',math('MULTIPLY',math('ADD',u,v),165)))
                b=math('ABSOLUTE',math('SINE',math('MULTIPLY',math('SUBTRACT',u,v),165)))
                weight=math('DIVIDE',power,total)
                heights.append(math('MULTIPLY',math('POWER',math('MULTIPLY',a,b),.45),weight))
                grooves.append(math('MULTIPLY',math('MAXIMUM',math('LESS_THAN',a,.10),math('LESS_THAN',b,.10)),weight))
            height=math('ADD',math('ADD',heights[0],heights[1]),heights[2]);distance=.0014
            groove=math('ADD',math('ADD',grooves[0],grooves[1]),grooves[2])
            grain=math('MULTIPLY',noise.outputs['Fac'],.18)
            l.new(math('ADD',math('MULTIPLY',math('SUBTRACT',1,groove),.72),grain),mix.inputs[0])
        else:
            geom=n.new('ShaderNodeNewGeometry');sep=n.new('ShaderNodeSeparateXYZ');l.new(geom.outputs['Normal'],sep.inputs[0])
            usex=math('GREATER_THAN',math('ABSOLUTE',sep.outputs['Y']),.55)
            u=math('ADD',math('MULTIPLY',x,usex),math('MULTIPLY',y,math('SUBTRACT',1,usex)))
            row=math('FLOOR',math('MULTIPLY',z,180));offset=math('MULTIPLY',math('MODULO',row,2),.5)
            u=math('SUBTRACT',math('FRACT',math('ADD',math('MULTIPLY',u,205),offset)),.5);v=math('SUBTRACT',math('FRACT',math('MULTIPLY',z,180)),.5)
            r=math('SQRT',math('ADD',math('MULTIPLY',u,u),math('MULTIPLY',math('MULTIPLY',v,v),1.4)))
            height=math('SUBTRACT',1,math('MINIMUM',math('MULTIPLY',math('ABSOLUTE',math('SUBTRACT',r,.33)),10),1));distance=.001
            l.new(height,mix.inputs[0])
    bump=n.new('ShaderNodeBump');bump.inputs['Strength'].default_value=.35 if kind=='mail' else .50 if kind=='quilt' else .22;bump.inputs['Distance'].default_value=distance;l.new(height,bump.inputs['Height']);l.new(bump.outputs[0],bsdf.inputs['Normal'])
    return mat


def build_sewn_headwear(design,rig,region,avatar,profile_path,design_path,out):
    if design.get('headwear_source'):
        from source_coif_headwear import build_source_coif
        return build_source_coif(design,rig,region,avatar,profile_path,design_path,out)
    style=design['headwear_style'];p,w,f,mi=geometry(rig,region,style)
    if len(f)>LIMITS[0]:raise ValueError(f'Headwear budget exceeded: {len(f)}')
    bpy.ops.object.select_all(action='SELECT');bpy.ops.object.delete(use_global=False)
    for a in list(bpy.data.actions):bpy.data.actions.remove(a)
    mesh=bpy.data.meshes.new(style);mesh.from_pydata([tuple(GAME_TO_BLENDER@Vector(v)) for v in p],[],f.tolist());mesh.update()
    obj=bpy.data.objects.new(style,mesh);bpy.context.collection.objects.link(obj);obj.select_set(True);bpy.context.view_layer.objects.active=obj
    for detail,thread in [(False,False),(True,False),(False,True)]:mesh.materials.append(material(STYLES[style]['kind'],detail,thread))
    for face,mat in zip(mesh.polygons,mi):face.material_index=int(mat);face.use_smooth=True
    bpy.ops.object.mode_set(mode='EDIT');bpy.ops.mesh.select_all(action='SELECT');bpy.ops.uv.smart_project(angle_limit=1.1,island_margin=.025);bpy.ops.object.mode_set(mode='OBJECT')
    bpy.context.scene.render.threads_mode='FIXED';bpy.context.scene.render.threads=4
    out=Path(out);out.mkdir(parents=True,exist_ok=True);prefix=f"worn_{design['type']}"
    for kind in ['albedo','normal','orm']:bake(obj,512,kind,out/(prefix+'_'+kind+'.png'))
    rows=[];uv=mesh.uv_layers.active.data
    for face in mesh.polygons:
        for loop in face.loop_indices:
            vi=mesh.loops[loop].vertex_index;n=GAME_TO_BLENDER.inverted()@mesh.corner_normals[loop].vector
            j=np.argsort(w[vi])[-4:][::-1];weight=w[vi,j];weight/=sum(weight)
            rows.append((p[vi],n,(uv[loop].uv.x,1-uv[loop].uv.y),j,weight))
    array=np.empty(len(rows),dtype=VERTEX)
    for i,row in enumerate(rows):
        for field,value in zip(['p','n','uv','j','w'],row):array[field][i]=value
    indices=np.arange(len(rows),dtype='<u4').reshape(-1,3)
    write(out/(prefix+'.yms'),array,indices,rig,(out/(prefix+'_albedo.png')).read_bytes())
    coverage=bytearray(len(rig['indices']))
    intended=intended_hair_coverage(rig,region,style)
    for index in intended:coverage[index]=1
    (out/(prefix+'.coverage')).write_bytes(coverage);write_ground(out/f"dropped_{design['type']}.yms",read(out/(prefix+'.yms')))
    bind_review_rig(obj,rig,array);bpy.ops.wm.save_as_mainfile(filepath=str((out/(prefix+'.blend')).resolve()),compress=True)
    digest=lambda path:hashlib.sha256(Path(path).read_bytes()).hexdigest()
    report=validate_bundle(out/(prefix+'.yms'),0,avatar)
    report.update(method='measured_sewn_headwear',avatar_sha256=digest(avatar),profile_sha256=digest(profile_path),design_sha256=digest(design_path),generator_sha256=digest(__file__),design=design,intended_covered_faces=intended,coverage_contract='subset of head hair candidates, all vertices above the authored opening, with 1.5mm interior margin',visual_review='pending',paid_credits=0)
    (out/(prefix+'.json')).write_text(json.dumps(report,indent=2)+'\n');print(prefix,style,len(f),'triangles',flush=True)
    return report

if __name__=='__main__':
    a=argparse.ArgumentParser(description=__doc__)
    for name in ['avatar','profile','designs','output']:a.add_argument('--'+name,type=Path,required=True)
    a.add_argument('--only',nargs='+',type=int);args=a.parse_args(sys.argv[sys.argv.index('--')+1:])
    rig=read(args.avatar);profile=json.loads(args.profile.read_text());designs=json.loads(args.designs.read_text())['garments'];reports=[]
    for design in designs:
        if 'headwear_style' in design and (not args.only or design['type'] in args.only):reports.append(build_sewn_headwear(design,rig,profile['regions']['head'],args.avatar,args.profile,args.designs,args.output))
    (args.output/'build.json').write_text(json.dumps(reports,indent=2)+'\n')
