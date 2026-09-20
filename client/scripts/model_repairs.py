"""Repairs for verified supplied meshes; unrelated replacement art is untouched."""
import hashlib
import numpy as np

SIGNATURES = {
    'stone_roof': 'e1aac4ace3226ebe91ec3fb33e579412aed0f483d92f30ce0e96bd51e2214064',
    'wooden_roof': '4472bf051df58ecfd5bc310aff5234090aa3ed620cca4fd78d87c54365f8d4c2',
    'brick_oven': '637ba3aaa0b493f665e400d210402a4c6d0a8ac1e28bfceec5e2c6acbae76dcf',
    'furnace': 'a5d38de03a95220468d19fd63a6631017630f070986e6fde21cefa5db4911365',
    'fishing_rod': '6d7d9efa19a6f890aec1f96d6fb698525744bb54f14dd716af2d6fd2578a102a',
    'metal_hammer_head': '5fe35333e90dc664d04394cccea5bf63345f7dd1f7fed544f1473c2270d16ad2',
    'shelf': '7a82b6d9972857d26635cde389ad89249782a952e8292f640184f9d194673737',
    'wooden_window': '23757d9f4baa9bc60903ac4f791d68d3a096e78dd52c292493570d794e2d15ef',
    'wooden_door': '1bae9a7fd7846fec0b1c5bd3e3e52e7fc2203b8c6fbb0b5150ca803ad11b41e4',
    'timber_wall': '9fc8b6f2fb034d9a9ab22e1ceb183a728460b4575c502f6a8a2ae2a7bbd44a13',
    'wooden_doorway': '8fb6eb436f7578cd0ca766b32c4ba6662757d5d73bbebc74da7e46be06420ef0',
}

def outside_rectangle(triangle, bounds):
    """Subtract an XY opening, interpolating all attributes at new edges."""
    remaining = list(triangle)
    result = []
    for axis, edge, sign in [(0,bounds[0],1),(0,bounds[1],-1),(1,bounds[2],1),(1,bounds[3],-1)]:
        inside, outside = [], []
        if not remaining: break
        for a,b in zip(remaining,remaining[1:]+remaining[:1]):
            da,db = sign*(a[axis]-edge),sign*(b[axis]-edge)
            (inside if da>=0 else outside).append(a)
            if (da<0)!=(db<0):
                v=a+(b-a)*(da/(da-db)); inside.append(v); outside.append(v)
        if len(outside)>=3:
            result.extend([outside[0],outside[i],outside[i+1]] for i in range(1,len(outside)-1))
        remaining=inside
    return result

def repair(key, positions, normals, uv, indices):
    signature=hashlib.sha256(positions.astype('<f4').tobytes()+indices.astype('<u4').tobytes()).hexdigest()
    if SIGNATURES.get(key)!=signature:
        return positions,normals,uv,indices
    vertices=np.c_[positions,normals,uv]
    triangles=indices.reshape(-1,3)
    if key in ('wooden_roof','stone_roof','brick_oven','furnace'):
        # Close only the verified horizontal underside. Functional oven/fire
        # openings stay above this plane; the roof gets a timber backing skin.
        lo,hi=positions.min(0),positions.max(0)
        centers=positions[triangles].mean(1)
        face_normals=normals[triangles].mean(1)
        axis=1 if key.endswith('_roof') else 2
        candidates=np.flatnonzero(face_normals[:,axis]>.6)
        target=(lo+hi)/2;target[axis]=hi[axis]
        sample=candidates[np.argmin(np.linalg.norm(centers[candidates]-target,axis=1))]
        sample_uv=uv[triangles[sample]].mean(0)
        if key=='furnace':
            angles=np.linspace(0,2*np.pi,25)[:-1]
            ring=np.c_[np.cos(angles)*.35,np.full(24,lo[1]-.0001),np.sin(angles)*.35]
        else:
            if key=='brick_oven':
                bottom=positions[positions[:,1]<lo[1]+.015]
                lo[[0,2]]=bottom.min(0)[[0,2]];hi[[0,2]]=bottom.max(0)[[0,2]]
            ring=np.array([[x,lo[1]-.0001,z] for x,z in
                           [(lo[0],lo[2]),(hi[0],lo[2]),(hi[0],hi[2]),(lo[0],hi[2])]])
        center=ring.mean(0);added=[]
        for a,b in zip(ring,np.roll(ring,-1,axis=0)):
            for normal,points in [(-1,(center,a,b)),(1,(center,b,a))]:
                for p in points:
                    point=p.copy();point[1]+=normal*.00002
                    # Non-degenerate UVs keep tangent-space normal maps valid.
                    texel=sample_uv+(p[[0,2]]-center[[0,2]])*.0001
                    added.append([*point,0,normal,0,*texel])
        out=np.concatenate((vertices,np.array(added)))
        return out[:,:3],out[:,3:6],out[:,6:8],np.r_[indices,np.arange(len(vertices),len(out))].astype(np.uint32)
    if key=='fishing_rod':
        # T2 duplicated the rod along a perpendicular axis. Keep the detailed
        # X-aligned component; do not weld disconnected functional pieces.
        _,weld=np.unique(np.round(positions,5),axis=0,return_inverse=True)
        parent=list(range(int(weld.max())+1))
        def root(i):
            while parent[i]!=i: parent[i]=parent[parent[i]]; i=parent[i]
            return i
        for tri in weld[triangles]:
            for i in tri[1:]: parent[root(i)]=root(tri[0])
        selected=root(weld[int(np.argmax(positions[:,0]))])
        keep=[tri for tri in triangles if root(weld[tri[0]])==selected]
        used,remapped=np.unique(np.array(keep).ravel(),return_inverse=True)
        kept=np.c_[positions[used],normals[used],uv[used]]
        # Keep the fine line as its own disconnected geometry, independent of
        # T2's rod surface. A 0.8 mm cord hangs from the tip at the final scale.
        tip_index=used[np.argmax(positions[used,0])]
        tip=positions[tip_index];texel=uv[tip_index]
        points=[tip+offset for offset in np.array([[0,0,0],[-.08,-.035,0],[-.2,-.065,0],[-.35,-.08,0]])]
        added=[]
        for a,b in zip(points,points[1:]):
            tangent=b-a;tangent/=np.linalg.norm(tangent)
            side=np.cross(tangent,[0,0,1]);up=np.cross(tangent,side)
            ring=[np.cos(t)*side+np.sin(t)*up for t in np.linspace(0,2*np.pi,4)[:-1]]
            for j in range(3):
                n0,n1=ring[j],ring[(j+1)%3]
                corners=[[*p,*n,*(texel+delta)] for p,n,delta in
                         [(a+n0*.0004,n0,[0,0]),(b+n0*.0004,n0,[.0001,0]),
                          (b+n1*.0004,n1,[.0001,.0001]),(a+n1*.0004,n1,[0,.0001])]]
                for ids in ((0,1,2),(0,2,3)):added.extend(corners[i] for i in ids)
        out=np.concatenate((kept,np.array(added)))
        return out[:,:3],out[:,3:6],out[:,6:8],np.r_[remapped,np.arange(len(kept),len(out))].astype(np.uint32)
    if key=='metal_hammer_head':
        # Close the missing interior end face in the peen, preserving the
        # separate through-eye used to mount the handle.
        from collections import Counter
        welded,weld=np.unique(np.round(positions,5),axis=0,return_inverse=True)
        edges=Counter(tuple(sorted(e)) for tri in weld[triangles]
                      for e in zip(tri,np.roll(tri,1)))
        boundary=np.unique([e for e,count in edges.items() if count==1])
        ring=welded[boundary]; center=ring.mean(axis=0)
        ring=ring[np.argsort(np.arctan2(ring[:,1]-center[1],ring[:,0]-center[0]))]
        sample=np.argmin(np.linalg.norm(positions-[.12,.1,.3],axis=1))
        added=[]
        for a,b in zip(ring,np.roll(ring,-1,axis=0)):
            added.extend([[*p,0,0,-1,*uv[sample]] for p in (center,b,a)])
        # The supplied peen also has a dark, recessed mouth. Seat a metal end
        # cap flush with its verified rectangular rim.
        rim=positions[positions[:,2]<-.45]
        lo,hi=rim.min(0),rim.max(0)
        cap=[[x,y,lo[2]-.0001,0,0,-1,*uv[sample]] for x,y in
             [(lo[0],lo[1]),(hi[0],lo[1]),(hi[0],hi[1]),(lo[0],hi[1])]]
        for ids in ((0,2,1),(0,3,2)): added.extend(cap[i] for i in ids)
        out=np.concatenate((vertices,np.array(added)))
        index=np.r_[indices,np.arange(len(vertices),len(out))].astype(np.uint32)
        return out[:,:3],out[:,3:6],out[:,6:8],index
    if key=='shelf':
        # Weld UV/normal seams for component analysis. Retain the four posts and
        # three shelf boards; remove the disconnected torn sheets around them.
        _,weld=np.unique(np.round(positions,5),axis=0,return_inverse=True)
        parent=list(range(int(weld.max())+1))
        def root(i):
            while parent[i]!=i: parent[i]=parent[parent[i]]; i=parent[i]
            return i
        for tri in weld[triangles]:
            for i in tri[1:]: parent[root(i)]=root(tri[0])
        groups={}
        for i,tri in enumerate(weld[triangles]): groups.setdefault(root(tri[0]),[]).append(i)
        keep=[]
        for group in groups.values():
            extent=np.ptp(positions[triangles[group]].reshape(-1,3),axis=0)
            if (extent[0]>.7 and extent[1]<.08 and extent[2]>.2) or (.04<extent[0]<.12 and extent[1]>.7 and extent[2]>.06):
                keep.extend(group)
        used,remapped=np.unique(triangles[sorted(keep)].ravel(),return_inverse=True)
        return positions[used],normals[used],uv[used],remapped.astype(np.uint32)
    low,high=positions.min(0),positions.max(0)
    opening = {'wooden_window':(-.109,.111,-.093,.189),
               'wooden_doorway':(-.12,.12,float(low[1])-.01,.2)}.get(key)
    result=[]
    for tri in vertices[triangles]:
        result.extend(outside_rectangle(tri,opening) if opening else [tri])
    # A thin inner timber skin closes the supplied panels' torn seams and
    # recessed edges. It sits behind the decorative boards, rails and ironwork.
    # Its full slot extent also meets neighbouring panels and the roof exactly.
    # Use a wood texel from the source lower board, not unrelated atlas padding.
    sample=np.argmin(np.linalg.norm(positions-[-.2,low[1]+.08,0],axis=1))
    for z,normal in [(-.001,-1),(.001,1)]:
        quad=np.array([[x,y,z,0,0,normal,*uv[sample]] for x,y in
                       [(low[0],low[1]),(high[0],low[1]),(high[0],high[1]),(low[0],high[1])]])
        for ids in [(0,1,2),(0,2,3)]:
            tri=quad[list(ids if normal>0 else ids[::-1])]
            result.extend(outside_rectangle(tri,opening) if opening else [tri])
    out=np.array(result).reshape(-1,8)
    return out[:,:3],out[:,3:6],out[:,6:8],np.arange(len(out),dtype=np.uint32)
