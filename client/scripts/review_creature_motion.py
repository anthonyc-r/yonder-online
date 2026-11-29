#!/usr/bin/env python3
"""Fixed-camera, fixed-scale review of shipped YMS motion including interpolation.

This diffuse software review complements the in-game PBR captures; it deliberately
keeps one framing throughout a clip so foot/root drift cannot hide in auto-framing.
"""
import argparse
from pathlib import Path
import numpy as np
from PIL import Image,ImageDraw
from import_biome_animals import write_yms
from render_static_yms_icon import render,unit
from test_player_avatar import tracks,runtime_pose,skin
from wearable_assets import read

def review(path,output,frame_count=24,clip_names=('walk','run','move','attack')):
 rig=read(path);v=rig['vertices'];key=path.stem.removeprefix('model_');output.mkdir(parents=True,exist_ok=True)
 clips=tracks(rig);allpoints=[]
 for name,(duration,joints) in clips.items():
  if name not in clip_names:continue
  for t in np.linspace(0,duration,12):allpoints.append(skin(v['p'],v['j'],v['w'],runtime_pose(rig,joints,t)))
 framing=np.concatenate(allpoints);framing=np.r_[framing,framing*np.array([1,0,1])]
 view=unit((6,.06,.7));right=unit(np.cross((0,1,0),view));up=np.cross(view,right)
 projected=framing@np.array([right,up,view]).T;low=projected[:,:2].min(0);high=projected[:,:2].max(0);scale=320*.84/max(high-low)
 def projection(points):
  xy=(np.asarray(points)@np.array([right,up,view]).T)[:,:2];xy=(xy-(low+high)/2)*scale+160;xy[:,1]=320-xy[:,1];return [tuple(a) for a in xy]
 for name,(duration,joints) in clips.items():
  if name not in clip_names:continue
  sheet=Image.new('RGB',(320*4,350*2),'#353b3e');sd=ImageDraw.Draw(sheet);frames=[]
  selected=np.linspace(0,frame_count-1,8).astype(int).tolist()
  for i in range(frame_count):
   matrices=runtime_pose(rig,joints,duration*i/frame_count);posed=v.copy();posed['p']=skin(v['p'],v['j'],v['w'],matrices)
   normal=np.einsum('nk,nkab,nb->na',v['w'],matrices[v['j'],:3,:3],v['n']);normal/=np.maximum(np.linalg.norm(normal,axis=1,keepdims=True),1e-12);posed['n']=normal
   tmp=output/(key+'-pose.yms');write_yms(tmp,posed,rig['indices'],rig['texture'])
   im=render(tmp,320,view,framing);frame=Image.new('RGB',(320,350),'#353b3e');draw=ImageDraw.Draw(frame)
   # Ground lines are world-space and remain fixed throughout the clip.
   for z in np.arange(-3,3.01,.25):draw.line(projection([[-2,0,z],[2,0,z]]),fill='#616e6d',width=1)
   for x in [-1,0,1]:draw.line(projection([[x,0,-3],[x,0,3]]),fill='#616e6d',width=1)
   frame.paste(im,(0,0),im);draw.text((10,326),f'{key} {name} | phase {i/frame_count:.2f}',fill='white');frames.append(frame)
   if i in selected:
    panel=selected.index(i);sheet.paste(frame,((panel%4)*320,(panel//4)*350))
  sheet.save(output/f'{key}-{name}.jpg',quality=93)
  frames[0].save(output/f'{key}-{name}.webp',save_all=True,append_images=frames[1:],duration=round(duration*1000/frame_count),loop=0,quality=88)
  tmp.unlink()
  print(key,name,flush=True)

if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--assets',type=Path,required=True);p.add_argument('--output',type=Path,required=True);p.add_argument('--frames',type=int,default=24);p.add_argument('--clips',nargs='+',default=['walk','run','move','attack']);p.add_argument('--only',nargs='+',default=['guard','bear','deer','horse','wolf','rabbit','dog','camel','reindeer','tapir']);a=p.parse_args()
 if a.frames<8:p.error('At least eight review phases are required')
 for key in a.only:review(a.assets/f'model_{key}.yms',a.output,a.frames,a.clips)
