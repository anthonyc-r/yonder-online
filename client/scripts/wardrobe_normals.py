"""Keep thin forged edges sharp without changing the UV layout or skin."""
import numpy as np


def construction_corner_normals(points,faces,materials,smooth_normals,angle_degrees=50):
    a,b,c=points[faces].transpose(1,0,2)
    area=np.cross(b-a,c-a);normal=area/np.maximum(np.linalg.norm(area,axis=1)[:,None],1e-12)
    adjacent=[[] for _ in points]
    for i,face in enumerate(faces):
        for v in face:adjacent[v].append(i)
    result=np.array(smooth_normals)[faces].copy();cutoff=np.cos(np.deg2rad(angle_degrees))
    for i,face in enumerate(faces):
        for k,v in enumerate(face):
            if materials[v]<.5:continue
            near=np.array(adjacent[v]);near=near[normal[near]@normal[i]>=cutoff]
            n=area[near].sum(0);length=np.linalg.norm(n)
            if length>1e-12:result[i,k]=n/length
    return result
