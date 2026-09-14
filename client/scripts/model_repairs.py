"""Repairs for verified supplied meshes; unrelated replacement art is untouched."""
import hashlib
import numpy as np

SIGNATURES = {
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
