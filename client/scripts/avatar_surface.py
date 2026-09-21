"""Conservative fitting-surface reduction: lock seams and preserve topology."""
import heapq
import numpy as np


def simplify(points, weights, faces, target):
    if len(faces)<=target:
        return points, weights, faces
    p=points.copy(); w=weights.copy(); f={i:list(map(int,face)) for i,face in enumerate(faces)}
    incident=[set() for _ in p]; edges={}; quadrics=np.zeros((len(p),4,4))
    for i,face in f.items():
        for v in face: incident[v].add(i)
        for a,b in zip(face,face[1:]+face[:1]):
            key=tuple(sorted((a,b))); edges[key]=edges.get(key,0)+1
        a,b,c=p[face]; normal=np.cross(b-a,c-a); length=np.linalg.norm(normal)
        if length>1e-12:
            normal/=length; plane=np.r_[normal,-normal.dot(a)]
            for v in face: quadrics[v]+=np.outer(plane,plane)
    locked={v for edge,count in edges.items() if count!=2 for v in edge}
    versions=np.zeros(len(p),dtype=int); queue=[]
    def neighbours(v):
        return {x for i in incident[v] for x in f[i] if x!=v}
    def offer(a,b):
        a,b=sorted((a,b))
        if a in locked or b in locked or not incident[a] or not incident[b]:return
        q=quadrics[a]+quadrics[b]; origin=np.r_[p[a],1.]; delta=np.r_[p[b]-p[a],0.]
        den=delta@q@delta
        t=float(np.clip(-(delta@q@origin)/den,0,1)) if den>1e-15 else .5
        point=origin+delta*t
        # Prefer local contractions and avoid collapsing across skinning changes.
        cost=float(point@q@point)+1e-5*np.dot(delta,delta)+1e-6*np.sum((w[a]-w[b])**2)
        heapq.heappush(queue,(cost,a,b,int(versions[a]),int(versions[b]),t))
    for a,b in edges:offer(a,b)
    while len(f)>target and queue:
        _,a,b,va,vb,t=heapq.heappop(queue)
        if versions[a]!=va or versions[b]!=vb or not incident[a] or not incident[b]:continue
        shared=incident[a]&incident[b]
        if len(shared)!=2:continue
        if neighbours(a)&neighbours(b)!={v for i in shared for v in f[i] if v not in (a,b)}:continue
        pos=p[a]*(1-t)+p[b]*t; touched=incident[a]|incident[b]; valid=True
        for i in touched-shared:
            old=p[f[i]]; new=np.array([pos if v in (a,b) else p[v] for v in f[i]])
            n=np.cross(old[1]-old[0],old[2]-old[0]); nn=np.cross(new[1]-new[0],new[2]-new[0])
            if np.linalg.norm(nn)<1e-10 or n.dot(nn)<.1*np.linalg.norm(n)*np.linalg.norm(nn):
                valid=False;break
        if not valid:continue
        affected={v for i in touched for v in f[i]}
        for i in list(touched):
            old=f.pop(i)
            for v in old:incident[v].remove(i)
            if i not in shared:
                f[i]=[a if v==b else v for v in old]
                for v in f[i]:incident[v].add(i)
        p[a]=pos; w[a]=w[a]*(1-t)+w[b]*t; quadrics[a]+=quadrics[b]
        for v in affected:versions[v]+=1
        for v in affected:
            for n in neighbours(v):offer(v,n)
    if len(f)>target:
        raise ValueError(f'Cannot reduce fitting surface to {target} faces without changing its seam/topology ({len(f)} remain)')
    faces=np.array(list(f.values())); used=np.unique(faces); remap=np.full(len(p),-1); remap[used]=np.arange(len(used))
    return p[used],w[used],remap[faces]
