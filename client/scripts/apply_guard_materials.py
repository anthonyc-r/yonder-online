#!/usr/bin/env python3
"""Apply a reviewed Meshy retexture without accepting generated geometry changes.

The retained source uses the existing guard UVs. Meshy normalizes and reorders
its GLB, so compare each position/UV pair after uniform normalization, then use
only its material maps on the unchanged source geometry and authored rig.
"""
import argparse,json,hashlib
from pathlib import Path
import numpy as np
from wearable_assets import read
from optimize_model_textures import read_glb,optimize
from import_item_models import accessor,texture
from guard_tower_assets import write_asset,GuardRig
from render_static_yms_icon import render


def apply(source,mesh_path,output):
    output.mkdir(parents=True,exist_ok=True)
    original=read(mesh_path);vertices=original['vertices']
    raw,doc,blob=read_glb(source);primitive=doc['meshes'][0]['primitives'][0];attrs=primitive['attributes']
    positions=accessor(doc,blob,attrs['POSITION']);uv=accessor(doc,blob,attrs['TEXCOORD_0'])
    height=np.ptp(vertices['p'][:,1]);positions=positions*height/np.ptp(positions[:,1])
    positions[:,1]-=positions[:,1].min()
    if len(positions)!=len(vertices):raise ValueError('Retexture changed vertex count')
    mapped=np.concatenate([np.argmin(np.linalg.norm(row[:,None,:3]-vertices['p'][None],axis=2)+
        .001*np.linalg.norm(row[:,None,3:]-vertices['uv'][None],axis=2),axis=1)
        for row in np.array_split(np.c_[positions,uv],32)])
    difference=float(np.linalg.norm(positions-vertices['p'][mapped],axis=1).max())
    if len(set(mapped))!=len(vertices) or difference>2e-6 or not np.array_equal(uv,vertices['uv'][mapped]):
        raise ValueError('Retexture changed the reviewed geometry/UV correspondence')
    optimized=output/'guard-textures-1024.glb'
    if optimized.resolve()==source.resolve():raise ValueError('Use the retained source GLB, not the derived texture staging file')
    optimized.unlink(missing_ok=True);optimize(source,optimized,1024)
    _,doc,blob=read_glb(optimized);material=doc['materials'][0];pbr=material['pbrMetallicRoughness']
    albedo=texture(doc,blob,pbr.get('baseColorTexture'),(255,255,255),pbr.get('baseColorFactor'))[0]
    for suffix,info,default in [('normal',material.get('normalTexture'),(128,128,255)),
                              ('orm',pbr.get('metallicRoughnessTexture'),(255,255,255))]:
        path=output/('model_guard_'+suffix+'.png')
        if path.is_symlink():path.unlink()
        path.write_bytes(texture(doc,blob,info,default)[0])
    write_asset(output/'model_guard.yms',vertices,original['indices'].ravel(),albedo,GuardRig(vertices['p'],original['indices']))
    neutral=output/'guard-neutral.yms';write_asset(neutral,vertices,original['indices'].ravel(),albedo)
    icon=output/'icon_guard.png'
    if icon.is_symlink():icon.unlink()
    render(neutral).save(icon);neutral.unlink()
    return dict(source_sha256=hashlib.sha256(raw).hexdigest(),maximum_geometry_correspondence_error_m=difference,
                original_uvs_retained=True,material_only=True,
                files={name:hashlib.sha256((output/name).read_bytes()).hexdigest() for name in
                       ['model_guard.yms','model_guard_normal.png','model_guard_orm.png','icon_guard.png']})

if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--source',type=Path,required=True)
    parser.add_argument('--mesh',type=Path,default=Path('client/assets/model_guard.yms'));parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args();report=apply(args.source,args.mesh,args.output)
    (args.output/'guard-material-validation.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report,indent=2))
