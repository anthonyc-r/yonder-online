#!/usr/bin/env python3
"""Build garment designs against a separately reviewed avatar body profile.

blender -b --python client/scripts/build_fitted_equipment.py -- \
  --avatar client/assets/player.yms --profile docs/art/equipment/fitted/original-body.json \
  --designs docs/art/equipment/fitted/designs.json --output tools/equipment-fitted/runtime

Fitted surfaces and construction use explicit source skinning. Reviewed rigid
headwear can use a versioned generated source mesh with an authored fit. Profile
triangle identities are guarded by the avatar hash; a new body needs a new
profile. Designs use named regions and retain their settings across bodies.
"""
import argparse, hashlib, heapq, json, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import bpy
import numpy as np
from mathutils import Vector
from wearable_assets import VERTEX, read, write, write_ground, validate_bundle, LIMITS
from fit_wearable import GAME_TO_BLENDER, bake, bind_review_rig
from avatar_surface import simplify
from wardrobe_shapes import head_shell, panels, shape_surface, seam_rims
from wardrobe_construction import construction
from authored_headwear import build_headwear

SUPPORTS_ANATOMICAL_GLOVES=True


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def source_region(rig, region):
    """Use complete source faces and their skinning, with exact coverage."""
    if region.get('shell')=='open_headwear':return head_shell(rig,region)
    source=rig['vertices']; dense=np.zeros((len(source),24))
    for k in range(4):
        np.add.at(dense,(np.arange(len(source)),source['j'][:,k]),source['w'][:,k])
    if 'joint' in region:
        names=[b[0].split(b'\0')[0].decode() for b in rig['bones']]
        joint=names.index(region['joint'])
        if region.get('boundary')!='source_seam':
            raise ValueError('Define seams in the source body; partial-face coverage is unsupported')
        selected=[i for i,face in enumerate(rig['indices']) if dense[face,joint].mean()>=.5]
    else:
        selected=region['faces']
    selected=[i for i in selected if i not in region.get('exclude_faces',[])]
    vertices=[];weights=[];faces=[];lookup={};covered=[]
    for face_index in selected:
        if not 0<=face_index<len(rig['indices']):raise ValueError('Invalid profile face')
        ids=rig['indices'][face_index];polygon=[(source['p'][i].astype(float),dense[i].copy()) for i in ids]
        covered.append(face_index)
        local=[]
        for p,w in polygon:
            key=tuple(np.round(p,6))
            if key not in lookup:
                lookup[key]=len(vertices);vertices.append(p);weights.append(w)
            else:
                # UV seams must agree on skinning; otherwise a profile needs
                # explicit seam repair rather than silently welding a crack.
                if not np.allclose(weights[lookup[key]],w,atol=.002):
                    raise ValueError('Source seam has conflicting skin weights')
            local.append(lookup[key])
        for j in range(1,len(local)-1):faces.append([local[0],local[j],local[j+1]])
    points,weights,faces=np.array(vertices),np.array(weights),np.array(faces)
    if 'surface_triangles' in region:
        points,weights,faces=simplify(points,weights,faces,region['surface_triangles'])
    return points,weights,faces,covered


def edges_of(faces):
    counts={}
    for face in faces:
        for a,b in zip(face,np.roll(face,-1)):
            edge=tuple(sorted((int(a),int(b))));counts[edge]=counts.get(edge,0)+1
    return counts


def refine(points,weights,faces,iterations):
    for _ in range(iterations):
        p=list(points);w=list(weights);mid={};next_faces=[];edges=edges_of(faces)
        for a,b,c in faces:
            mids=[];polygon=[]
            for x,y in [(a,b),(b,c),(c,a)]:
                key=tuple(sorted((int(x),int(y))))
                polygon.append(x)
                if edges[key]==1:
                    mids.append(None);continue
                if key not in mid:
                    mid[key]=len(p);p.append((points[x]+points[y])/2);w.append((weights[x]+weights[y])/2)
                mids.append(mid[key]);polygon.append(mid[key])
            if None in mids:
                # Preserve the body's original seam edges. Skinning a new
                # interpolated vertex is not equivalent to interpolating the
                # original posed edge when its endpoints have different weights.
                centre=len(p);p.append((points[a]+points[b]+points[c])/3);w.append((weights[a]+weights[b]+weights[c])/3)
                next_faces.extend((x,y,centre) for x,y in zip(polygon,polygon[1:]+polygon[:1]))
            else:
                ab,bc,ca=mids;next_faces.extend([(a,ab,ca),(ab,b,bc),(ca,bc,c),(ab,bc,ca)])
        points,weights,faces=np.array(p),np.array(w),np.array(next_faces)
    return points,weights,faces


def surface(points,faces):
    normals=np.zeros_like(points)
    for a,b,c in faces:
        n=np.cross(points[b]-points[a],points[c]-points[a])
        for i in [a,b,c]:normals[i]+=n
    normals/=np.maximum(np.linalg.norm(normals,axis=1)[:,None],1e-10)
    return normals


def edge_distances(points,edges):
    distance=np.full(len(points),np.inf);adj=[[] for _ in points];queue=[]
    for (a,b),count in edges.items():
        length=np.linalg.norm(points[a]-points[b]);adj[a].append((b,length));adj[b].append((a,length))
        if count==1:
            for i in [a,b]:distance[i]=0;heapq.heappush(queue,(0,i))
    while queue:
        d,i=heapq.heappop(queue)
        if d>distance[i]:continue
        for j,length in adj[i]:
            if d+length<distance[j]:distance[j]=d+length;heapq.heappush(queue,(distance[j],j))
    return distance


def fitted_surface(rig,region,design):
    if design.get('anatomical_glove'):
        from wardrobe_gloves import glove_surface
        return glove_surface(rig,region,design)
    points,weights,faces,covered=source_region(rig,region)
    points,weights,faces=refine(points,weights,faces,min(design['subdivide'],region.get('max_subdivide',design['subdivide'])))
    reference=points.copy();edges=edges_of(faces)
    boundary={i for e,n in edges.items() if n==1 for i in e}
    neighbours=[set() for _ in points]
    for a,b in edges:neighbours[a].add(b);neighbours[b].add(a)
    relaxed=points.copy()
    for _ in range(design.get('relax_iterations',1)):
        previous=relaxed.copy()
        for i,near in enumerate(neighbours):
            if i not in boundary and near:relaxed[i]+=(previous[list(near)].mean(axis=0)-previous[i])*design['relax']
    points=relaxed;normals=surface(points,faces)
    if design.get('shaped'):
        points,_=shape_surface(points,weights,normals,edge_distances(points,edges),design)
    else:points+=normals*design['ease']
    if design.get('seam_rims'):
        points,weights,faces,reference,boundary=seam_rims(points,weights,faces,reference,edges)
    return points,weights,faces,covered,reference,boundary,edges


def garment_material(kind,trim,region='torso'):
    mat=bpy.data.materials.new('Authored '+kind);mat.use_nodes=True
    nodes=mat.node_tree.nodes;links=mat.node_tree.links;shader=nodes.get('Principled BSDF')
    def math(op,a,b=None):
        n=nodes.new('ShaderNodeMath');n.operation=op
        for i,value in enumerate([a,b] if b is not None else [a]):
            if isinstance(value,(int,float)):n.inputs[i].default_value=value
            else:links.new(value,n.inputs[i])
        return n.outputs[0]
    def opening():
        # A short central opening with reinforced edging, stitches and small
        # fastenings. It terminates above the waist belt and only affects front.
        front=math('LESS_THAN',y,-.045)
        upper=math('GREATER_THAN',z,1.19)
        placket=math('MULTIPLY',math('MULTIPLY',front,upper),math('LESS_THAN',math('ABSOLUTE',x),.016))
        facing=nodes.new('ShaderNodeMixRGB');links.new(placket,facing.inputs[0]);links.new(shader.inputs['Base Color'].links[0].from_socket,facing.inputs[1]);facing.inputs[2].default_value=(.064,.041,.024,1)
        links.new(facing.outputs[0],shader.inputs['Base Color'])
        stitch=math('MULTIPLY',math('MULTIPLY',front,upper),math('MULTIPLY',math('LESS_THAN',math('ABSOLUTE',math('SUBTRACT',math('ABSOLUTE',x),.012)),.0012),math('GREATER_THAN',math('SINE',math('MULTIPLY',z,710)),.2)))
        thread=nodes.new('ShaderNodeMixRGB');links.new(stitch,thread.inputs[0]);links.new(facing.outputs[0],thread.inputs[1]);thread.inputs[2].default_value=(.35,.25,.125,1)
        links.new(thread.outputs[0],shader.inputs['Base Color'])
    # Rest object coordinates make physically sized detail independent of UV
    # island packing and transferable to a differently proportioned avatar.
    coord=nodes.new('ShaderNodeTexCoord');split=nodes.new('ShaderNodeSeparateXYZ');links.new(coord.outputs['Object'],split.inputs[0])
    x,y,z=[split.outputs[k] for k in ['X','Y','Z']]
    # The old X/Z projection collapsed rings to stripes on the sides. Blend
    # front/back and side projections using the actual rest-surface normal.
    geometry=nodes.new('ShaderNodeNewGeometry');normal=nodes.new('ShaderNodeSeparateXYZ')
    links.new(geometry.outputs['Normal'],normal.inputs[0])
    side=math('GREATER_THAN',math('ABSOLUTE',normal.outputs['X']),math('ABSOLUTE',normal.outputs['Y']))
    ucoord=math('ADD',math('MULTIPLY',x,math('SUBTRACT',1,side)),math('MULTIPLY',y,side))
    noise=nodes.new('ShaderNodeTexNoise');noise.inputs['Scale'].default_value=250;noise.inputs['Detail'].default_value=2
    links.new(coord.outputs['Object'],noise.inputs['Vector'])
    if kind=='mail':
        # Staggered elliptical rings, baked into the normal/albedo atlas.
        row=math('FLOOR',math('MULTIPLY',z,145));offset=math('MULTIPLY',math('MODULO',row,2),.5)
        u=math('SUBTRACT',math('FRACT',math('ADD',math('MULTIPLY',ucoord,180),offset)),.5)
        v=math('SUBTRACT',math('FRACT',math('MULTIPLY',z,145)),.5)
        radius=math('SQRT',math('ADD',math('MULTIPLY',u,u),math('MULTIPLY',math('MULTIPLY',v,v),1.5)))
        height=math('SUBTRACT',1,math('MINIMUM',math('MULTIPLY',math('ABSOLUTE',math('SUBTRACT',radius,.34)),9),1))
        colour=(.26,.29,.30,1);dark=(.045,.053,.06,1);metal=.82;rough=.49;strength=.55;distance=.0011
    elif kind=='quilt':
        # Diamond channels on the fitted silhouette; no floating quilt panels.
        a=math('SINE',math('MULTIPLY',math('ADD',ucoord,z),64));b=math('SINE',math('MULTIPLY',math('SUBTRACT',ucoord,z),64))
        height=math('MULTIPLY',math('ABSOLUTE',a),math('ABSOLUTE',b))
        colour=(.19,.060,.041,1);dark=(.075,.021,.015,1);metal=0;rough=.87;strength=.45;distance=.002
    elif kind=='leather':
        # Dyed hide: broad, restrained colour variation over a fine pebble grain.
        # Detail is in metres, so gloves and the chest share the same grain size.
        noise.inputs['Scale'].default_value=12
        noise.inputs['Detail'].default_value=3
        dye=nodes.new('ShaderNodeMixRGB')
        dye.inputs[1].default_value=(.135,.057,.025,1)
        dye.inputs[2].default_value=(.235,.112,.052,1)
        links.new(noise.outputs['Fac'],dye.inputs[0])
        pores=nodes.new('ShaderNodeTexVoronoi');pores.feature='DISTANCE_TO_EDGE'
        pores.inputs['Scale'].default_value=210
        links.new(coord.outputs['Object'],pores.inputs['Vector'])
        grain=math('MINIMUM',math('MULTIPLY',pores.outputs['Distance'],7),1)
        fine=nodes.new('ShaderNodeTexNoise');fine.inputs['Scale'].default_value=650
        fine.inputs['Detail'].default_value=2
        links.new(coord.outputs['Object'],fine.inputs['Vector'])
        height=math('ADD',math('MULTIPLY',grain,.75),math('MULTIPLY',fine.outputs['Fac'],.25))
        grain_colour=nodes.new('ShaderNodeMixRGB');grain_colour.blend_type='MULTIPLY'
        grain_colour.inputs[0].default_value=1
        links.new(dye.outputs[0],grain_colour.inputs[1])
        links.new(math('ADD',.8,math('MULTIPLY',height,.2)),grain_colour.inputs[2])
        edge=nodes.new('ShaderNodeAttribute');edge.attribute_name='edge_distance'
        # Soft burnishing at cut edges, with a narrow rubbed highlight. No
        # repeating horizontal bands: those read as painted stripes in motion.
        burnish=math('MAXIMUM',math('SUBTRACT',1,math('DIVIDE',edge.outputs['Fac'],trim)),0)
        worn=math('MAXIMUM',math('SUBTRACT',1,math('DIVIDE',edge.outputs['Fac'],.0025)),0)
        border=nodes.new('ShaderNodeMixRGB');border.inputs[2].default_value=(.065,.027,.012,1)
        links.new(math('MULTIPLY',burnish,.55),border.inputs[0])
        links.new(grain_colour.outputs[0],border.inputs[1])
        wear=nodes.new('ShaderNodeMixRGB');wear.inputs[2].default_value=(.29,.155,.076,1)
        links.new(math('MULTIPLY',worn,.3),wear.inputs[0]);links.new(border.outputs[0],wear.inputs[1])
        links.new(wear.outputs[0],shader.inputs['Base Color'])
        shader.inputs['Metallic'].default_value=0
        roughness=math('SUBTRACT',math('ADD',.5,math('MULTIPLY',noise.outputs['Fac'],.14)),math('MULTIPLY',burnish,.07))
        links.new(roughness,shader.inputs['Roughness'])
        bump=nodes.new('ShaderNodeBump');bump.inputs['Strength'].default_value=.4
        bump.inputs['Distance'].default_value=.00065
        links.new(height,bump.inputs['Height']);links.new(bump.outputs[0],shader.inputs['Normal'])
        if region=='torso':opening()
        return construction_material(mat)
    elif kind=='plate':
        noise.inputs['Scale'].default_value=55
        height=noise.outputs['Fac'];colour=(.37,.40,.42,1);dark=(.25,.275,.30,1);metal=.94;rough=.31;strength=.12;distance=.0002
    else:
        # Keep subpixel fibres out of the albedo. Regular high-contrast weave
        # at 512px caused visible moire across animated arms and trousers.
        height=noise.outputs['Fac'];colour=(.34,.29,.215,1);dark=(.315,.269,.20,1);metal=0;rough=.94;strength=.16;distance=.0003
        if 'leg' in region:colour=(.16,.18,.16,1);dark=(.148,.167,.148,1)
        elif 'foot' in region or 'hand' in region:colour=(.13,.08,.045,1);dark=(.115,.07,.039,1)
    mix=nodes.new('ShaderNodeMixRGB');mix.inputs[1].default_value=dark;mix.inputs[2].default_value=colour;links.new(height,mix.inputs[0])
    edge=nodes.new('ShaderNodeAttribute');edge.attribute_name='edge_distance';band=math('LESS_THAN',edge.outputs['Fac'],trim)
    border=nodes.new('ShaderNodeMixRGB');links.new(band,border.inputs[0]);links.new(mix.outputs[0],border.inputs[1]);border.inputs[2].default_value=(.065,.037,.017,1)
    links.new(border.outputs[0],shader.inputs['Base Color']);shader.inputs['Roughness'].default_value=rough;shader.inputs['Metallic'].default_value=metal
    if kind=='plate':
        field=nodes.new('ShaderNodeAttribute');field.attribute_name='plate_field'
        steel=nodes.new('ShaderNodeMixRGB');steel.inputs[1].default_value=(.035,.042,.05,1)
        links.new(mix.outputs[0],steel.inputs[2]);links.new(field.outputs['Fac'],steel.inputs[0])
        edging=nodes.new('ShaderNodeMixRGB');edging.inputs[2].default_value=(.095,.13,.17,1)
        links.new(steel.outputs[0],edging.inputs[1]);links.new(band,edging.inputs[0]);links.new(edging.outputs[0],shader.inputs['Base Color'])
        links.new(math('ADD',.75,math('MULTIPLY',field.outputs['Fac'],-.29)),shader.inputs['Roughness'])
        links.new(math('ADD',.2,math('MULTIPLY',field.outputs['Fac'],.7)),shader.inputs['Metallic'])
    if region=='torso' and kind in ['linen','quilt']:opening()
    bump=nodes.new('ShaderNodeBump');bump.inputs['Strength'].default_value=strength;bump.inputs['Distance'].default_value=distance;links.new(height,bump.inputs['Height']);links.new(bump.outputs[0],shader.inputs['Normal'])
    return construction_material(mat)


def construction_material(mat):
    """Bake the same physically separate straps/hardware as the worn mesh."""
    nodes=mat.node_tree.nodes;links=mat.node_tree.links;shader=nodes.get('Principled BSDF')
    attribute=nodes.new('ShaderNodeAttribute');attribute.attribute_name='construction_material'
    hardware=nodes.new('ShaderNodeMath');hardware.operation='GREATER_THAN';hardware.inputs[1].default_value=.5
    links.new(attribute.outputs['Fac'],hardware.inputs[0])
    geometry=nodes.new('ShaderNodeNewGeometry');normal=nodes.new('ShaderNodeMixRGB')
    links.new(hardware.outputs[0],normal.inputs[0]);links.new(shader.inputs['Normal'].links[0].from_socket,normal.inputs[1])
    links.new(geometry.outputs['Normal'],normal.inputs[2]);links.new(normal.outputs[0],shader.inputs['Normal'])
    for identity,colour,roughness,metallic in [
        (1,(.043,.022,.012,1),.66,0),
        (2,(.34,.23,.085,1),.34,.82),
        (3,(.33,.365,.39,1),.4,.94),
        (4,(.072,.048,.028,1),.86,0),
    ]:
        mask=nodes.new('ShaderNodeMath');mask.operation='COMPARE';mask.inputs[1].default_value=identity;mask.inputs[2].default_value=.1
        links.new(attribute.outputs['Fac'],mask.inputs[0])
        for parameter,value in [('Base Color',colour),('Roughness',roughness),('Metallic',metallic)]:
            socket=shader.inputs[parameter];mix=nodes.new('ShaderNodeMixRGB')
            links.new(mask.outputs[0],mix.inputs[0])
            if socket.is_linked:links.new(socket.links[0].from_socket,mix.inputs[1])
            elif parameter=='Base Color':mix.inputs[1].default_value=socket.default_value
            else:mix.inputs[1].default_value=(socket.default_value,)*3+(1,)
            mix.inputs[2].default_value=value if parameter=='Base Color' else (value,)*3+(1,)
            links.new(mix.outputs[0],socket)
    return mat


def build(avatar,profile_path,design_path,out,only=None):
    profile=json.loads(profile_path.read_text());designs=json.loads(design_path.read_text())
    if profile['avatar_sha256']!=digest(avatar):raise ValueError('Avatar changed: author a matching body profile before rebuilding')
    rig=read(avatar)
    if len(rig['bones'])!=24 or not {'idle','walk','run','attack','swim','swim_idle','die'}<={n for n,_ in rig['clips']}:raise ValueError('Different skeleton requires explicit animation retargeting')
    out.mkdir(parents=True,exist_ok=True);reports=[]
    for design in designs['garments']:
        item=design['type']
        if only and item not in only:continue
        slot=(item-242)%10
        if not 242<=item<292:raise ValueError('Expected wearable item ID')
        region=profile['regions'][design['region']]
        if 'headwear_style' in design:
            from sewn_headwear import build_sewn_headwear
            reports.append(build_sewn_headwear(design,rig,region,avatar,profile_path,design_path,out));continue
        if 'source_asset' in design:
            if slot!=0:raise ValueError('Authored source path is supported for rigid headwear only')
            reports.append(build_headwear(design,rig,region,avatar,profile_path,design_path,out));continue
        points,weights,faces,covered,reference,boundary,edges=fitted_surface(rig,region,design)
        points,weights,faces,construction_ids=construction(points,weights,faces,design)
        distance=edge_distances(points,edges_of(faces))
        if len(faces)>LIMITS[slot]:raise ValueError('Design exceeds slot budget; reduce profile density or subdivision')
        bpy.ops.object.select_all(action='SELECT');bpy.ops.object.delete(use_global=False)
        for action in list(bpy.data.actions):bpy.data.actions.remove(action)
        mesh=bpy.data.meshes.new('Fitted surface');mesh.from_pydata([tuple(GAME_TO_BLENDER @ Vector(p)) for p in points],[],faces.tolist());mesh.update()
        obj=bpy.data.objects.new('Fitted '+design['region'],mesh);bpy.context.collection.objects.link(obj);obj.select_set(True);bpy.context.view_layer.objects.active=obj
        for face in mesh.polygons:face.use_smooth=True
        attribute=mesh.attributes.new('edge_distance','FLOAT','POINT')
        attribute.data.foreach_set('value',np.minimum(distance,1).astype(np.float32))
        detail=mesh.attributes.new('construction_material','FLOAT','POINT')
        detail.data.foreach_set('value',construction_ids.astype(np.float32))
        field=mesh.attributes.new('plate_field','FLOAT','POINT')
        field.data.foreach_set('value',panels(points,weights,design['region']).astype(np.float32))
        if design.get('anatomical_glove'):
            from wardrobe_gloves import glove_material
            material=glove_material(design['material'],design['trim_width'],design['region'],garment_material)
        else:material=garment_material(design['material'],design['trim_width'],design['region'])
        mesh.materials.append(material)
        bpy.ops.object.mode_set(mode='EDIT');bpy.ops.mesh.select_all(action='SELECT');bpy.ops.uv.smart_project(angle_limit=1.1,island_margin=.025);bpy.ops.object.mode_set(mode='OBJECT')
        if design.get('construction_edges'):
            from wardrobe_normals import construction_corner_normals
            rest_normals=np.array([GAME_TO_BLENDER.inverted() @ vertex.normal for vertex in mesh.vertices])
            corner_normals=construction_corner_normals(points,faces,construction_ids,rest_normals)
            mesh.normals_split_custom_set([tuple(GAME_TO_BLENDER @ Vector(n)) for n in corner_normals.reshape(-1,3)])
        bpy.context.scene.render.threads_mode='FIXED';bpy.context.scene.render.threads=4
        prefix=f'worn_{item}';size=1024 if slot==1 else 512
        for kind in ['albedo','normal','orm']:bake(obj,size,kind,out/(prefix+'_'+kind+'.png'))
        uv=mesh.uv_layers.active.data;rows=[]
        for polygon in mesh.polygons:
            for k in polygon.loop_indices:
                vertex=mesh.loops[k].vertex_index;p=points[vertex];n=Vector(corner_normals[polygon.index,k-polygon.loop_start]) if design.get('construction_edges') else GAME_TO_BLENDER.inverted() @ mesh.vertices[vertex].normal
                joints=np.argsort(weights[vertex])[-4:][::-1];w=weights[vertex,joints];w/=w.sum()
                rows.append((p,n,(uv[k].uv.x,1-uv[k].uv.y),joints,w))
        array=np.empty(len(rows),dtype=VERTEX)
        for i,row in enumerate(rows):
            for name,value in zip(['p','n','uv','j','w'],row):array[name][i]=value
        indices=np.arange(len(rows),dtype='<u4').reshape(-1,3)
        write(out/(prefix+'.yms'),array,indices,rig,(out/(prefix+'_albedo.png')).read_bytes())
        coverage=bytearray(len(rig['indices']))
        for index in set(covered)|set(region.get('hide_faces',[])):coverage[index]=1
        (out/(prefix+'.coverage')).write_bytes(coverage)
        write_ground(out/f'dropped_{item}.yms',read(out/(prefix+'.yms')))
        bind_review_rig(obj,rig,array)
        bpy.ops.wm.save_as_mainfile(filepath=str((out/(prefix+'.blend')).resolve()),compress=True)
        report=validate_bundle(out/(prefix+'.yms'),slot,avatar)
        report.update(method='avatar_surface_template',avatar_sha256=digest(avatar),profile_sha256=digest(profile_path),design_sha256=digest(design_path),design=design,visual_review='pending',source_boundary_vertices=len(boundary),paid_credits=0)
        (out/(prefix+'.json')).write_text(json.dumps(report,indent=2)+'\n');reports.append(report)
        print(f'FITTED {item}: {len(faces)} triangles, {len(boundary)} attached boundary vertices',flush=True)
    (out/'build.json').write_text(json.dumps(reports,indent=2)+'\n')

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--avatar',type=Path,required=True);p.add_argument('--profile',type=Path,required=True);p.add_argument('--designs',type=Path,required=True);p.add_argument('--output',type=Path,required=True);p.add_argument('--only',type=int,nargs='+')
    a=p.parse_args(sys.argv[sys.argv.index('--')+1:]);build(a.avatar,a.profile,a.designs,a.output,a.only)
