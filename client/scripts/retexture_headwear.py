#!/usr/bin/env python3
"""Export fitted headwear for fixed-UV Meshy texturing; import maps only.

The paid call is external. Runtime positions, weights, normals, UVs, masks and
indices are never replaced by generated geometry.
"""
import argparse, hashlib, io, json, struct
from pathlib import Path
import numpy as np
from PIL import Image
from import_item_models import accessor
from import_player_avatar import image_bytes, png
from optimize_model_textures import read_glb
from retexture_wardrobe import replace_embedded, surface_hash
from wearable_assets import read

def sha(p): return hashlib.sha256(Path(p).read_bytes()).hexdigest()

def export(args):
    args.output.mkdir(parents=True,exist_ok=True)
    path=args.assets/f'worn_{args.type}.yms';mesh=read(path);v=mesh['vertices']
    unique,remap=np.unique(np.c_[v['p'],v['n'],v['uv']].astype('<f4'),axis=0,return_inverse=True)
    doc=dict(asset=dict(version='2.0',generator='Yonder fitted headwear texture source'),scene=0,scenes=[dict(nodes=[0])],nodes=[dict(mesh=0)],meshes=[],materials=[dict(name='headwear',doubleSided=True,pbrMetallicRoughness=dict(baseColorFactor=[.7,.7,.7,1],metallicFactor=0,roughnessFactor=.8))],buffers=[],bufferViews=[],accessors=[]);blob=bytearray()
    def attribute(values,kind,component=5126):
        data=np.asarray(values,dtype={5126:'<f4',5123:'<u2'}[component]);blob.extend(b'\0'*(-len(blob)%4));view=len(doc['bufferViews']);doc['bufferViews'].append(dict(buffer=0,byteOffset=len(blob),byteLength=data.nbytes));blob.extend(data.tobytes())
        value=dict(bufferView=view,componentType=component,count=len(data),type=kind)
        if kind=='VEC3':value.update(min=data.min(0).tolist(),max=data.max(0).tolist())
        doc['accessors'].append(value);return len(doc['accessors'])-1
    attr=dict(POSITION=attribute(unique[:,:3],'VEC3'),NORMAL=attribute(unique[:,3:6],'VEC3'),TEXCOORD_0=attribute(unique[:,6:],'VEC2'));idx=attribute(remap[mesh['indices']].ravel(),'SCALAR',5123)
    doc['meshes']=[dict(primitives=[dict(attributes=attr,indices=idx,material=0)])];doc['buffers']=[dict(byteLength=len(blob))];encoded=json.dumps(doc,separators=(',',':')).encode();encoded+=b' '*(-len(encoded)%4);blob.extend(b'\0'*(-len(blob)%4))
    target=args.output/f'{args.type}-input.glb';target.write_bytes(struct.pack('<4sII',b'glTF',2,28+len(encoded)+len(blob))+struct.pack('<II',len(encoded),0x4e4f534a)+encoded+struct.pack('<II',len(blob),0x004e4942)+blob)
    (args.output/f'{args.type}-input.json').write_text(json.dumps(dict(type=args.type,input_sha256=sha(target),surface_sha256=surface_hash(mesh),source_sha256=sha(path)),indent=2)+'\n')
    print(target)

def import_maps(args):
    root=args.output;manifest=json.loads((root/f'{args.type}-input.json').read_text());path=args.assets/f'worn_{args.type}.yms';mesh=read(path)
    assert surface_hash(mesh)==manifest['surface_sha256'],'Fitted headwear changed during texture generation'
    _,doc,blob=read_glb(args.result);_,original,source=read_glb(root/f'{args.type}-input.glb')
    assert len(doc['meshes'])==1 and len(doc['meshes'][0]['primitives'])==1
    dst=doc['meshes'][0]['primitives'][0];src=original['meshes'][0]['primitives'][0]
    def mapping(d,b,p):
        xyz=accessor(d,b,p['attributes']['POSITION']).astype(float);xyz=(xyz-(xyz.max(0)+xyz.min(0))/2)/np.ptp(xyz,axis=0).max();return np.c_[xyz,accessor(d,b,p['attributes']['TEXCOORD_0'])]
    before,after=mapping(original,source,src),mapping(doc,blob,dst)
    def nearest(a,b):return np.concatenate([np.sqrt(((a[o:o+128,None]-b[None])**2).sum(2).min(1)) for o in range(0,len(a),128)])
    error=nearest(after,before);assert error.max()<1e-4,'Generated UV/geometry correspondence changed'
    source_error=nearest(before,after);faces=accessor(original,source,src['indices']).reshape(-1,3);xyz=accessor(original,source,src['attributes']['POSITION']);areas=np.linalg.norm(np.cross(xyz[faces[:,1]]-xyz[faces[:,0]],xyz[faces[:,2]]-xyz[faces[:,0]]),axis=1)/2
    missing=float(areas[(source_error[faces]>1e-4).any(1)].sum());assert missing<1e-5,'Generated maps lost meaningful fitted surface'
    mat=doc['materials'][dst['material']];pbr=mat['pbrMetallicRoughness'];images={k:Image.open(io.BytesIO(image_bytes(doc,blob,v))).convert('RGB') for k,v in dict(albedo=pbr['baseColorTexture'],normal=mat['normalTexture'],orm=pbr['metallicRoughnessTexture']).items()}
    images={k:im.resize((512,512),Image.Resampling.LANCZOS) for k,im in images.items()}
    normal=np.array(images['normal']);normal[:,:,1]=255-normal[:,:,1];images['normal']=Image.fromarray(normal)
    orm=np.array(images['orm']);orm[:,:,0]=255;orm[:,:,2]=220 if args.type==272 else 0
    orm[:,:,1]=np.clip(orm[:,:,1],105 if args.type==272 else 155,245);images['orm']=Image.fromarray(orm)
    report=json.loads(path.with_suffix('.json').read_text())
    for k,im in images.items():
        data=png(im);(args.assets/f'worn_{args.type}_{k}.png').write_bytes(data)
        if k=='albedo':replace_embedded(path,data);replace_embedded(args.assets/f'dropped_{args.type}.yms',data)
    assert surface_hash(read(path))==manifest['surface_sha256']
    report.update(sha256=sha(path),texture_source=dict(method='meshy_fixed_uv_headwear',task_id=args.task_id,input_sha256=manifest['input_sha256'],output_sha256=sha(args.result),maximum_mapping_error=float(error.max()),cleaned_sliver_area_square_metres=missing,orm_material_calibrated=True,geometry='unchanged'),visual_review='pending',paid_credits=10)
    for name in report['artifacts']:report['artifacts'][name]=sha(args.assets/name)
    path.with_suffix('.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report['texture_source'],indent=2))

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('operation',choices=['export','import']);p.add_argument('--type',type=int,required=True)
    for name in ['assets','output']:p.add_argument('--'+name,type=Path,required=True)
    p.add_argument('--result',type=Path);p.add_argument('--task-id');args=p.parse_args();export(args) if args.operation=='export' else import_maps(args)
