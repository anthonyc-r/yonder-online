#!/usr/bin/env python3
"""Build the batch contact sheets, compact inventory and optional Codex review."""
import argparse
import base64
import io
import json
import math
from pathlib import Path
from PIL import Image, ImageDraw

ROOT=Path(__file__).resolve().parents[2]
ART=ROOT/'docs/art/meshy-batch'
TITLES=['Tools and materials','Farming','Fish and legacy items','Structures and inhabitants']

def embedded(path,size):
    image=Image.open(path).convert('RGBA');image.thumbnail(size)
    output=io.BytesIO();image.save(output,format='WEBP',quality=84)
    return 'data:image/webp;base64,'+base64.b64encode(output.getvalue()).decode()

def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--canvas',type=Path)
    args=parser.parse_args()
    manifest=json.loads((ART/'manifest.json').read_text())
    audit=json.loads((ART/'runtime-validation.json').read_text())
    renderer=json.loads((ART/'renderer-validation.json').read_text())
    records=[];batches=[]
    for batch in range(1,5):
        assets=[a for a in manifest['assets'] if a['batch']==batch]
        sheet=Image.new('RGB',(1152,math.ceil(len(assets)/6)*224),'#deded5');draw=ImageDraw.Draw(sheet)
        for index,a in enumerate(assets):
            x,y=(index%6)*192,(index//6)*224
            image=Image.open(ART/'review'/f'front_{a["key"]}.png').convert('RGBA');image.thumbnail((176,176))
            sheet.paste(image,(x+(192-image.width)//2,y),image)
            draw.text((x+5,y+180),a['key'].replace('_',' '),fill='black')
            draw.text((x+5,y+197),f"ID {a['id']} | {a['actual_triangles']} / {a['target_triangles']} tris",fill='black')
            r={'key':a['key'],'id':a['id'],'batch':batch,'name':a['key'].replace('_',' '),
               'triangles':a['actual_triangles'],'target':a['target_triangles'],
               'texture':a['validation']['optimization']['texture_limit'],
               'credits':sum(t['consumed_credits'] for t in a['attempts']),
               'attempts':len(a['attempts']),'qa':a['qa']['notes'],
               'bounds':a['import_record']['bounds'],'status':a['status'],
               'reference':str((ART/a['reference'].split('docs/art/meshy-batch/')[-1]).resolve()),
               'views':[str((ART/'review'/f'{v}_{a["key"]}.png').resolve()) for v in ('front','rear','side','bottom')]}
            records.append(r)
        sheet.save(ART/'review'/f'batch-{batch}.png')
        runtime_key=['batch1-held-hatchet','batch2-farming','batch3-fish','batch4-trader'][batch-1]
        preview=renderer.get(runtime_key,{})
        batches.append({'number':batch,'title':TITLES[batch-1],'count':len(assets),
                        'triangles':sum(a['actual_triangles'] for a in assets),
                        'credits':sum(t['consumed_credits'] for a in assets for t in a['attempts']),
                        'runtime':preview})
    summary={'integrated':sum(a['status']=='integrated' for a in manifest['assets']),
             'credits':manifest['consumed_credits'],'budget':manifest['budget_credits'],
             'generations':manifest['submitted_generations'],'triangles':sum(r['triangles'] for r in records),
             'technical_passed':audit['passed'],'batches':batches,'assets':records}
    (ART/'inventory.json').write_text(json.dumps(summary,indent=2)+'\n')
    if not args.canvas:return
    for r in records:r['images']=[embedded(Path(p),(160,160)) for p in r['views']]
    for batch in batches:
        if batch['runtime'].get('preview'):
            batch['image']=embedded(ROOT/batch['runtime']['preview'],(960,600))
    component=r'''
import {Stack,Row,Grid,H1,H2,Text,Table,Button,TextInput,useState,useHostTheme} from "cursor/canvas";
const data = __DATA__;
export default function MeshyReview(){
 const theme=useHostTheme();const [batch,setBatch]=useState(1);const [query,setQuery]=useState("");const [selected,setSelected]=useState(data.assets[0].key);
 const group=data.batches.find(b=>b.number===batch)!;
 const rows=data.assets.filter(a=>a.batch===batch&&a.name.includes(query.toLowerCase()));
 const current=data.assets.find(a=>a.key===selected)!;
 return <Stack gap={20} style={{padding:24,color:theme.text.primary,background:theme.bg.editor}}>
  <H1>87 missing assets · Meshy T2 review</H1>
  <Text>{data.integrated} integrated · {data.technical_passed} technical checks passed · {data.triangles.toLocaleString()} triangles across the unique models</Text>
  <Row gap={28}><H2>{data.credits.toLocaleString()} credits used</H2><Text>{data.budget-data.credits} credits unused · {data.generations-87} replacement generations</Text></Row>
  <Text tone="secondary">Static characters, 512–2,048 px runtime PBR maps. Original GLBs retained locally. Sources: Meshy task journals, imported models and Vulkan captures, 20 September 2026.</Text>
  <Row gap={8} wrap>{data.batches.map(b=><div key={b.number}><Button onClick={()=>{setBatch(b.number);setSelected(data.assets.find(a=>a.batch===b.number)!.key);setQuery("");}}>{b.number}. {b.title}</Button></div>)}</Row>
  <H2>{group.title} · {group.count} assets · {group.credits} credits</H2>
  {'image' in group&&<img src={group.image} alt={group.title+' in the real game renderer'} style={{width:'100%',maxWidth:960}}/>}
  <Text size="small" tone="secondary">{group.runtime.summary}</Text>
  {batch===2&&<Text>Dense crop fixture: 288 plants at four growth scales. About 19.7 frames/s including loading at 2560 × 1600 on the local Radeon Pro 5700 XT/MoltenVK. Zero validation errors; dense crop rendering remains a performance limitation.</Text>}
  <TextInput value={query} onChange={setQuery} placeholder="Find an asset in this batch"/>
  <Grid columns="minmax(340px,1fr) minmax(300px,1fr)" gap={24} align="start">
   <Table headers={["Asset / stable ID","Triangles","Target","Texture"]} rows={rows.map(a=>[
    <Button onClick={()=>setSelected(a.key)}>{a.name} · {a.id}</Button>,a.triangles,a.target,a.texture+' px'])}/>
   <Stack gap={12} style={{position:'sticky',top:12}}>
    <H2>{current.name}</H2>
    <Grid columns={2} gap={8}>{current.images.map((src,i)=><div key={i}><Stack gap={4}><img src={src} alt={current.name+' '+['front','rear','side','underside'][i]} style={{width:'100%',maxWidth:220,background:theme.fill.tertiary}}/><Text size="small">{['Front','Rear','Side','Underside'][i]}</Text></Stack></div>)}</Grid>
    <Text>{current.qa}</Text>
    <Text size="small">{current.triangles} triangles · {current.texture} px · {current.credits} credits · {current.attempts} generation{current.attempts===1?'':'s'}</Text>
    <Text size="small">Bounds in metres: {current.bounds.map(p=>p.map(n=>n.toFixed(3)).join(', ')).join(' → ')}</Text>
    <a href={current.reference} style={{color:theme.text.link}}>Isolated generation reference</a>
   </Stack>
  </Grid>
 </Stack>;
}
'''
    args.canvas.write_text(component.replace('__DATA__',json.dumps(summary,separators=(',',':'))))

if __name__=='__main__':main()
