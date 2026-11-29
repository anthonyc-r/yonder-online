"""Anatomical gloves on the canonical source hand, with locked wrist seams.

The source already carries five separate digits. Generic garment inflation and
relaxation are inappropriate at this scale: they merge the fingers into mittens.
This module keeps their topology, limits the leather shell to millimetres, and
fits cuff/armour construction to measured hand sections. It changes no rig.
"""
import numpy as np
from wardrobe_edges import separate_corners


def hand_frame(points, faces, region):
    from build_fitted_equipment import edges_of
    boundary=sorted({v for edge,count in edges_of(faces).items() if count==1 for v in edge})
    if not boundary:raise ValueError('A glove needs the original open wrist boundary')
    wrist=points[boundary].mean(0)
    _,_,axes=np.linalg.svd(points[boundary]-wrist,full_matrices=False)
    along=axes[-1]
    if along.dot(points.mean(0)-wrist)<0:along=-along
    outward=np.array([1. if region=='left_hand' else -1.,0,0])
    outward-=along*outward.dot(along);outward/=np.linalg.norm(outward)
    across=np.cross(along,outward);across/=np.linalg.norm(across)
    return wrist,np.array([across,along,outward]).T


def glove_surface(rig, region, design):
    from build_fitted_equipment import source_region,edges_of,surface,edge_distances
    from wardrobe_shapes import seam_rims
    from mathutils import Vector
    from mathutils.bvhtree import BVHTree
    points,weights,faces,covered=source_region(rig,region)
    reference=points.copy();edges=edges_of(faces)
    if design.get('glove_finger_smoothing',False):
        origin,basis=hand_frame(points,faces,design['region']);depth=((points-origin)@basis)[:,1]
        blend=np.clip((depth/max(depth.max(),1e-8)-.36)/.3,0,1)
        boundary={v for edge,count in edges.items() if count==1 for v in edge};blend[list(boundary)]=0
        neighbours=[set() for _ in points]
        for a,b in edges:neighbours[a].add(b);neighbours[b].add(a)
        # Paired positive/negative Laplacian steps remove the generated source's
        # isolated sharp finger folds without shrinking the whole glove. The
        # palm/wrist, source topology and all skinning remain unchanged.
        for strength in [.35,-.36]*4:
            old=points.copy()
            for i,near in enumerate(neighbours):
                if near and blend[i]:points[i]+=strength*blend[i]*(old[list(near)].mean(0)-old[i])
    normals=surface(points,faces)
    thickness={'linen':.0012,'quilt':.0016,'leather':.0016,'mail':.0018,'plate':.0018}[design['material']]
    thickness=float(design.get('glove_thickness',thickness))
    distance=edge_distances(points,edges)
    # Reduce swelling in narrow webs; adjacent fingers must remain separated.
    tree=BVHTree.FromPolygons([Vector(p) for p in points],faces.tolist(),all_triangles=True)
    shell=np.full(len(points),thickness)
    for i,(point,normal) in enumerate(zip(points,normals)):
        hit,_,_,gap=tree.ray_cast(Vector(point+normal*.00005),Vector(normal),thickness*3)
        if hit is not None and gap>.00005:shell[i]=min(shell[i],max(.00015,gap*.3))
    points+=normals*shell[:,None]
    points,weights,faces,reference,boundary=seam_rims(points,weights,faces,reference,edges)
    return points,weights,faces,covered,reference,boundary,edges


def section_loops(points,weights,faces,origin,basis,value):
    """Exact triangle/plane sections, preserving separate fingers and weights."""
    local=(points-origin)@basis;lookup={};samples=[];adj={}
    def vertex(p,w):
        key=tuple(np.round(p,7))
        if key not in lookup:lookup[key]=len(samples);samples.append((p,w));adj[len(samples)-1]=set()
        return lookup[key]
    for face in faces:
        crossings=[]
        for a,b in zip(face,np.roll(face,-1)):
            da,db=local[a,1]-value,local[b,1]-value
            if da*db<0:
                t=da/(da-db);crossings.append(vertex(points[a]*(1-t)+points[b]*t,weights[a]*(1-t)+weights[b]*t))
        if len(crossings)==2:
            a,b=crossings;adj[a].add(b);adj[b].add(a)
    remaining=set(adj);loops=[]
    while remaining:
        stack=[min(remaining)];component=set()
        while stack:
            node=stack.pop()
            if node in component:continue
            component.add(node);remaining.discard(node);stack.extend(adj[node]-component)
        if len(component)>2:loops.append([samples[i] for i in sorted(component)])
    return sorted(loops,key=lambda s:np.mean([((p-origin)@basis)[0] for p,w in s]))


def glove_construction(points,weights,faces,design):
    """Close cuff and separate dorsal/knuckle plates over a leather glove."""
    origin,basis=hand_frame(points,faces,design['region'])
    local=(points-origin)@basis;length=float(local[:,1].max())
    p=list(points);w=list(weights);f=list(faces);ids=[0.]*len(points)
    cuff_width=.014 if design['material']=='plate' else .011
    sections=[];segments=20
    cuff_start=next((v for v in np.linspace(.007,.023,17)
                     if len(section_loops(points,weights,faces,origin,basis,v))==1
                     and len(section_loops(points,weights,faces,origin,basis,v+cuff_width))==1),None)
    if cuff_start is None:raise ValueError('No continuous proximal wrist section for glove cuff')
    for level in [cuff_start,cuff_start+cuff_width]:
        loops=section_loops(points,weights,faces,origin,basis,level)
        if len(loops)!=1:raise ValueError('Glove cuff section must be one wrist loop')
        samples=loops[0];centre=np.mean([s[0] for s in samples],axis=0)
        angles=np.array([np.arctan2(((p-centre)@basis)[2],((p-centre)@basis)[0]) for p,_ in samples]);order=np.argsort(angles)
        angles=angles[order];samples=[samples[i] for i in order];ring=[]
        for angle in np.linspace(-np.pi,np.pi,segments,endpoint=False):
            right=int(np.searchsorted(angles,angle))%len(angles);left=(right-1)%len(angles)
            a,b=angles[left],angles[right]
            if b<=a:b+=2*np.pi
            t=((angle+2*np.pi if angle<a else angle)-a)/(b-a)
            pos=samples[left][0]*(1-t)+samples[right][0]*t;weight=samples[left][1]*(1-t)+samples[right][1]*t
            radial=pos-centre;radial-=basis[:,1]*radial.dot(basis[:,1]);radial/=max(np.linalg.norm(radial),1e-8)
            ring.append((pos,weight,radial))
        sections.append(ring)
    start=len(p);material=3. if design['material']=='plate' else 4.
    # 1.6mm raised top and 0.8mm return; no old 9mm minimum offset/flare.
    for offset,ring in [(.0028,sections[0]),(.0028,sections[1]),(.0005,sections[0]),(.0005,sections[1])]:
        for pos,weight,radial in ring:p.append(pos+radial*offset);w.append(weight);ids.append(material)
    for a,b in [(0,1),(1,3),(3,2),(2,0)]:
        for i in range(segments):
            j=(i+1)%segments;quad=[start+a*segments+i,start+a*segments+j,start+b*segments+j,start+b*segments+i]
            if (a,b) in [(1,3),(2,0)]:
                # Returned edges need separate normals from the band face.
                # Sharing them makes a 2mm cuff shade like a thick padded ring.
                quad=separate_corners(p,w,ids,quad)
            f.extend([[quad[0],quad[2],quad[1]],[quad[0],quad[3],quad[2]]])
    if design['material']!='plate':
        def cuff_sample(angle,along):
            index=(angle+np.pi)/(2*np.pi)*segments;left=int(np.floor(index))%segments;right=(left+1)%segments;t=index%1
            samples=[]
            for ring in sections:
                q0,w0,n0=ring[left];q1,w1,n1=ring[right]
                samples.append((q0*(1-t)+q1*t,w0*(1-t)+w1*t,n0*(1-t)+n1*t))
            q0,w0,n0=samples[0];q1,w1,n1=samples[1]
            normal=n0*(1-along)+n1*along;normal/=np.linalg.norm(normal)
            return q0*(1-along)+q1*along+normal*.00315,w0*(1-along)+w1*along
        # Restrained stitches on the visible back of the turned cuff. They
        # are submillimetre bound thread strips, not painted finger creases.
        for along in [.18,.82]:
            for angle in np.linspace(np.pi*.14,np.pi*.86,8):
                start_thread=len(p)
                for a,v in [(angle-.025,along-.022),(angle+.025,along-.022),(angle+.025,along+.022),(angle-.025,along+.022)]:
                    q,weight=cuff_sample(a,v);p.append(q);w.append(weight);ids.append(2.)
                f.extend([[start_thread,start_thread+2,start_thread+1],[start_thread,start_thread+3,start_thread+2]])
    if design['material']=='plate':
        from mathutils import Vector
        from mathutils.bvhtree import BVHTree
        tree=BVHTree.FromPolygons([Vector(q) for q in points],faces.tolist(),all_triangles=True)
        def project(u,v):
            source=origin+basis@np.array([u,v,.12])
            hit,_,face,_=tree.ray_cast(Vector(source),Vector(-basis[:,2]),.3)
            if hit is None:return None
            q=np.array(hit);a,b,c=points[faces[face]];ab=b-a;ac=c-a;aq=q-a
            denominator=ab.dot(ab)*ac.dot(ac)-ab.dot(ac)**2
            if denominator<1e-16:return None
            beta=(ac.dot(ac)*aq.dot(ab)-ab.dot(ac)*aq.dot(ac))/denominator
            gamma=(ab.dot(ab)*aq.dot(ac)-ab.dot(ac)*aq.dot(ab))/denominator
            weight=weights[faces[face]].T@np.array([1-beta-gamma,beta,gamma])
            weight=np.maximum(weight,0);weight/=weight.sum()
            return q,weight
        def plate_patch(rows):
            samples=[];columns=len(rows[0])
            for row in rows:
                for u,v in row:
                    sample=project(u,v)
                    if sample is None:return False
                    samples.append(sample)
            start=len(p);count=len(samples);nr=len(rows)
            for depth in [.0030,.0004]:
                for q,weight in samples:p.append(q+basis[:,2]*depth);w.append(weight);ids.append(3.)
            def quad(a,b,c,d,reverse=False):
                triangles=[[a,b,c],[a,c,d]]
                f.extend([t[::-1] for t in triangles] if reverse else triangles)
            for row in range(nr-1):
                for col in range(columns-1):
                    a=start+row*columns+col;b=a+1;c=b+columns;d=a+columns
                    quad(a,b,c,d);quad(a+count,b+count,c+count,d+count,True)
            perimeter=list(range(columns))+[r*columns+columns-1 for r in range(1,nr)]+list(range(count-2,count-columns-1,-1))+[r*columns for r in range(nr-2,0,-1)]
            for a,b in zip(perimeter,perimeter[1:]+perimeter[:1]):
                edge=[start+a,start+a+count,start+b+count,start+b];separate=separate_corners(p,w,ids,edge)
                quad(*separate)
            return True
        # Five-row dorsal plate tapers at the wrist. It ends before the finger
        # webs, so those joints remain visibly separated leather gussets.
        rows=[]
        for fraction,width_scale in [(.16,.62),(.22,.7),(.29,.73),(.36,.75),(.42,.76)]:
            ring=section_loops(points,weights,faces,origin,basis,length*fraction)[0]
            coords=np.array([(q-origin)@basis for q,_ in ring]);left,right=np.quantile(coords[:,0],[.04,.96])
            # Thumb flare must not turn the metacarpal plate into a mitten.
            centre=(left+right)/2;half=(right-left)*width_scale/2
            rows.append([(u,length*fraction) for u in np.linspace(centre-half,centre+half,5)])
        if not plate_patch(rows):raise ValueError('Dorsal glove plate left the source hand')
        # Section topology finds the actual separate digits of each hand. A
        # short cap on each proximal finger and thumb keeps the leather webs
        # open; no invented finger bones or mirrored bind assumption is used.
        ring_level=next((v for v in np.linspace(.55,.675,26)
                         if len(section_loops(points,weights,faces,origin,basis,length*v))==5),None)
        if ring_level is None:raise ValueError('The source hand must retain five separate digits')
        fingers=section_loops(points,weights,faces,origin,basis,length*ring_level)
        for ring in fingers:
            coords=np.array([(q-origin)@basis for q,_ in ring]);centre=coords[:,0].mean();half=np.ptp(coords[:,0])*.27
            applied=plate_patch([[(centre+t*half,length*v) for t in [-1,0,1]] for v in [ring_level-.012,ring_level+.009,ring_level+.03]])
            if not applied:
                applied=plate_patch([[(centre+t*half*.7,length*v) for t in [-1,0,1]] for v in [ring_level-.007,ring_level,ring_level+.007]])
            if not applied:raise ValueError('Finger plate must fit its own measured digit')
    return np.array(p),np.array(w),np.array(f),np.array(ids)


def glove_material(kind,trim,region,base_material):
    """Leather palms/fingers, differentiated cuffs, and real steel islands."""
    import bpy
    material=base_material('leather',.003,region)
    material.name='Anatomical '+kind+' glove'
    nodes=material.node_tree.nodes;links=material.node_tree.links;shader=nodes.get('Principled BSDF')
    for node in nodes:
        if node.type=='BUMP':node.inputs['Distance'].default_value=.00014;node.inputs['Strength'].default_value=.28
        elif node.type=='TEX_VORONOI':node.inputs['Scale'].default_value=700
    attribute=next(n for n in nodes if n.type=='ATTRIBUTE' and n.attribute_name=='construction_material')
    # Family-specific leather colours preserve the accepted outfit identity.
    colours={'linen':(.24,.15,.075,1),'quilt':(.15,.055,.030,1),'leather':(.12,.048,.022,1),'mail':(.070,.050,.032,1),'plate':(.055,.036,.021,1)}
    mask=nodes.new('ShaderNodeMath');mask.operation='LESS_THAN';mask.inputs[1].default_value=.5;links.new(attribute.outputs['Fac'],mask.inputs[0])
    noise=nodes.new('ShaderNodeTexNoise');noise.inputs['Scale'].default_value=310;noise.inputs['Detail'].default_value=2
    coord=nodes.new('ShaderNodeTexCoord');links.new(coord.outputs['Object'],noise.inputs['Vector'])
    dye=nodes.new('ShaderNodeMixRGB');links.new(noise.outputs['Fac'],dye.inputs[0]);colour=colours[kind]
    dye.inputs[1].default_value=tuple(c*.86 for c in colour[:3])+(1,);dye.inputs[2].default_value=colour
    mix=nodes.new('ShaderNodeMixRGB');links.new(mask.outputs[0],mix.inputs[0]);links.new(shader.inputs['Base Color'].links[0].from_socket,mix.inputs[1]);links.new(dye.outputs[0],mix.inputs[2]);links.new(mix.outputs[0],shader.inputs['Base Color'])
    cuff=nodes.new('ShaderNodeMath');cuff.operation='COMPARE';cuff.inputs[1].default_value=4;cuff.inputs[2].default_value=.1;links.new(attribute.outputs['Fac'],cuff.inputs[0])
    colour={'linen':(.28,.235,.17,1),'quilt':(.16,.035,.024,1),'leather':(.075,.031,.014,1),'mail':(.042,.036,.027,1),'plate':(.1,.1,.1,1)}[kind]
    mixed=nodes.new('ShaderNodeMixRGB');links.new(cuff.outputs[0],mixed.inputs[0]);links.new(mix.outputs[0],mixed.inputs[1]);mixed.inputs[2].default_value=colour;links.new(mixed.outputs[0],shader.inputs['Base Color'])
    thread=nodes.new('ShaderNodeMath');thread.operation='COMPARE';thread.inputs[1].default_value=2;thread.inputs[2].default_value=.1;links.new(attribute.outputs['Fac'],thread.inputs[0])
    for parameter,value in [('Base Color',(.38,.29,.18,1)),('Metallic',(0,0,0,1)),('Roughness',(.9,.9,.9,1))]:
        socket=shader.inputs[parameter];mix=nodes.new('ShaderNodeMixRGB');links.new(thread.outputs[0],mix.inputs[0])
        if socket.is_linked:links.new(socket.links[0].from_socket,mix.inputs[1])
        else:mix.inputs[1].default_value=(socket.default_value,)*3+(1,)
        mix.inputs[2].default_value=value;links.new(mix.outputs[0],socket)
    return material


def install_hooks(builder):
    """Staging/rebuild adapter; the main builder can integrate these three hooks."""
    if getattr(builder,'SUPPORTS_ANATOMICAL_GLOVES',False):return
    original_surface=builder.fitted_surface;original_construction=builder.construction;original_material=builder.garment_material
    def fitted(rig,region,design):
        return glove_surface(rig,region,design) if design.get('anatomical_glove') else original_surface(rig,region,design)
    def constructed(points,weights,faces,design):
        return glove_construction(points,weights,faces,design) if design.get('anatomical_glove') else original_construction(points,weights,faces,design)
    builder.fitted_surface=fitted;builder.construction=constructed
    builder.garment_material=lambda kind,trim,region:glove_material(kind,trim,region,original_material) if 'hand' in region else original_material(kind,trim,region)
