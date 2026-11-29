#!/usr/bin/env python3
"""Restore reviewed fixed-UV maps after hardware normal refinement.

Requires exact original positions, UVs, skin weights and coverage; only split
normals may differ. Calibrate generated steel midtones through the metallic
mask, preserving leather, texture detail and the roughness/normal maps.
"""
import argparse,json,hashlib,shutil,sys
from pathlib import Path
import numpy as np
from PIL import Image
from wearable_assets import read,write,write_ground,validate_bundle


def polish(source,target,item,midpoint=145):
    before=read(source/f'worn_{item}.yms');after=read(target/f'worn_{item}.yms')
    if not np.array_equal(before['indices'],after['indices']):raise ValueError('Plate topology changed')
    if before['bone_data']!=after['bone_data']:raise ValueError('Plate bind skeleton changed')
    for field in ['p','j','w','uv']:
        if not np.array_equal(before['vertices'][field],after['vertices'][field]):raise ValueError('Plate '+field+' changed')
    if (source/f'worn_{item}.coverage').read_bytes()!=(target/f'worn_{item}.coverage').read_bytes():raise ValueError('Plate coverage changed')
    albedo=Image.open(source/f'worn_{item}_albedo.png').convert('RGB')
    colour=np.array(albedo,dtype=float);orm=Image.open(source/f'worn_{item}_orm.png').convert('RGB')
    metallic=np.asarray(orm.resize(albedo.size,Image.Resampling.BILINEAR),dtype=float)[:,:,2]/255
    # Narrow the selection to highly metallic, nearly neutral steel. Warm brass
    # and oxide accents keep their colour instead of becoming silver hardware.
    saturation=np.ptp(colour,axis=2)/np.maximum(colour.max(axis=2),1)
    mask=np.clip((metallic-.55)/.25,0,1)*np.clip((.34-saturation)/.18,0,1)
    luminance=colour@np.array([.2126,.7152,.0722]);chosen=mask>.8
    median=float(np.median(luminance[chosen])) if np.any(chosen) else midpoint
    gain=max(1,min(1.85,midpoint/max(median,1)))
    calibrated=np.clip(colour*gain,0,235)
    result=colour*(1-mask[:,:,None])+calibrated*mask[:,:,None]
    destination=target/f'worn_{item}_albedo.png'
    Image.fromarray(np.round(result).astype('uint8')).save(destination)
    for kind in ['normal','orm']:shutil.copy2(source/f'worn_{item}_{kind}.png',target/f'worn_{item}_{kind}.png')
    write(target/f'worn_{item}.yms',after['vertices'],after['indices'],after,destination.read_bytes())
    write_ground(target/f'dropped_{item}.yms',read(target/f'worn_{item}.yms'))
    result=dict(type=item,source_sha256=hashlib.sha256((source/f'worn_{item}.yms').read_bytes()).hexdigest(),steel_median_before=median,gain=gain,positions_uvs_weights_coverage='unchanged',edge_normals='refined')
    metadata=target/f'worn_{item}.json'
    if metadata.exists():
        report=json.loads(metadata.read_text());report.update(validate_bundle(target/f'worn_{item}.yms',(item-242)%10))
        report['material_polish']=result;metadata.write_text(json.dumps(report,indent=2)+'\n')
    return result

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--source',required=True,type=Path);p.add_argument('--target',required=True,type=Path);p.add_argument('--types',required=True,type=int,nargs='+');a=p.parse_args()
    reports=[polish(a.source,a.target,item) for item in a.types]
    (a.target/'plate-polish.json').write_text(json.dumps(reports,indent=2)+'\n');print(json.dumps(reports,indent=2))
