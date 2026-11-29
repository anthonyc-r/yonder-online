"""Reusable garment cuts, measured head shells and articulated surface shaping.

Body coordinates come from the selected fitting surface; designs contain no
avatar triangle IDs. Seams retain the original body weights on both rim loops.
"""
import numpy as np


def wardrobe_profile(profile, manifest):
    budgets={'torso':460,'left_arm':350,'right_arm':344,'left_hand':340,'right_hand':340,
             'left_leg':450,'right_leg':450,'left_foot':430,'right_foot':430}
    for name,region in profile['regions'].items():
        if name=='head':
            region['fit_faces']=region['faces'];region['faces']=manifest['selections']['hair']
            region['shell']='open_headwear'
        else:region['surface_triangles']=budgets[name]
    profile['notes']='Full wardrobe fitting profile. Locked shared body seams with rim returns; measured open head shells cover hair while preserving the face. Designs remain independent of topology.'
    return profile


def head_measurements(rig,region):
    source=rig['vertices'][np.unique(rig['indices'][region['fit_faces']])]
    head=np.sum(source['w']*np.isin(source['j'],[21,22,23]),axis=1)
    # A horizontal neck cut can also cross raised shirt collars/shoulders.
    # Those are not valid measurements for the wearer's actual skull.
    measured=source['p'][head>.75]
    if len(measured)<20:raise ValueError('Head fitting region has insufficient Head-weighted geometry')
    return measured.min(axis=0),measured.max(axis=0)


def head_shell(rig, region):
    lo,hi=head_measurements(rig,region)
    size=hi-lo
    centre=np.array([(lo[0]+hi[0])/2,lo[1]+size[1]*.55,(lo[2]+hi[2])/2])
    radii=np.array([size[0]*.43,size[1]*.39,size[2]*.48])
    points=[centre+np.array([0,radii[1],0])];faces=[];segments=24;rings=10
    for row in range(1,rings+1):
        for col in range(segments):
            theta=col*2*np.pi/segments
            # Open brow in front, down over the nape behind. Face and beard stay.
            end=1.34+.94*(1-np.cos(theta))/2
            phi=end*row/rings
            points.append(centre+radii*np.array([np.sin(phi)*np.sin(theta),np.cos(phi),np.sin(phi)*np.cos(theta)]))
    for col in range(segments):faces.append([0,1+col,1+(col+1)%segments])
    for row in range(rings-1):
        for col in range(segments):
            a=1+row*segments+col;b=1+row*segments+(col+1)%segments;c=a+segments;d=b+segments
            faces.extend([[a,c,b],[b,c,d]])
    points=np.array(points);faces=np.array(faces)
    # Correct orientation without relying on the caller's axis convention.
    for i,(a,b,c) in enumerate(faces):
        if np.cross(points[b]-points[a],points[c]-points[a]).dot((points[[a,b,c]].mean(0)-centre))<0:faces[i]=[a,c,b]
    weights=np.zeros((len(points),24));weights[:,21]=1
    return points,weights,faces,region['faces']


def panels(points,weights,region):
    """Raised plate fields separated at the actual weighted joints."""
    if region=='head':return np.ones(len(points))
    if region=='torso':
        y=(points[:,1]-points[:,1].min())/max(np.ptp(points[:,1]),1e-6)
        # Breast/back plates above three overlapping-looking waist lames.
        return np.where(y>.3,1.,.45+.45*np.square(np.sin(y*np.pi*10)))
    chains={'left_arm':[13,14],'right_arm':[17,18],'left_leg':[1,2],'right_leg':[5,6],
            'left_hand':[15],'right_hand':[19],'left_foot':[3,4],'right_foot':[7,8]}
    strength=weights[:,chains[region]].max(axis=1)
    field=np.clip((strength-.56)/.34,0,1)
    if 'arm' in region or 'leg' in region:
        height=(points[:,1]-points[:,1].min())/max(np.ptp(points[:,1]),1e-6)
        hinge=.54 if 'arm' in region else .46
        field*=1-np.exp(-np.square((height-hinge)/.06))
    return field


def shape_surface(points,weights,normals,distance,design):
    kind=design['material'];region=design['region'];ease=design['ease']
    interior=np.clip(distance/.035,0,1)
    relief=panels(points,weights,region)
    if region=='head' and kind in ['linen','quilt']:
        # Cloth caps sit closer to the skull than rigid helmet bowls. Preserve
        # the lower reference loop as a small turned brim in seam_rims.
        points=points.copy();centre=(points.min(0)+points.max(0))/2
        points[:,0]=centre[0]+(points[:,0]-centre[0])*.91
        points[:,2]=centre[2]+(points[:,2]-centre[2])*.93
        points[:,1]-=interior*.018
    if kind=='plate':
        thickness=ease+interior*(.019*relief)
        if region=='torso':
            height=(points[:,1]-points[:,1].min())/max(np.ptp(points[:,1]),1e-6)
            # A convex cuirass with a restrained medial keel and a narrowed
            # waist, rather than an inflated copy of the undershirt.
            chest=np.exp(-np.square((height-.66)/.25))
            thickness+=interior*np.maximum(normals[:,2],0)*(.015+.032*chest+.017*np.exp(-np.square(points[:,0]/.047)))
            thickness+=interior*.021*np.clip((.30-height)/.30,0,1)
        if 'arm' in region:
            height=(points[:,1]-points[:,1].min())/max(np.ptp(points[:,1]),1e-6)
            thickness+=interior*.035*np.clip((height-.68)*5,0,1) # shoulder cap
        if region=='head':
            # A raised medial crest, with a flared rolled brow.
            mid=(points[:,0].min()+points[:,0].max())/2
            thickness+=.012*np.exp(-np.square((points[:,0]-mid)/.018))+.006*(1-interior)
        if 'leg' in region:
            height=(points[:,1]-points[:,1].min())/max(np.ptp(points[:,1]),1e-6)
            thickness+=interior*.018*np.exp(-np.square((height-.51)/.07))*np.maximum(normals[:,2],0)
    elif kind=='leather':
        thickness=ease+interior*.008
    elif kind=='quilt':thickness=ease+interior*.014
    elif kind=='mail':thickness=ease+interior*.009
    else:thickness=ease+interior*.006
    if region=='torso' and kind in ['linen','quilt','leather']:
        y=(points[:,1]-points[:,1].min())/max(np.ptp(points[:,1]),1e-6)
        thickness+=interior*.008*np.clip((.34-y)/.34,0,1) # restrained draped hem
        # Broad vertical drape comes from geometry and remains visible in the
        # silhouette; fine woven/quilted texture is left to the normal map.
        if kind in ['linen','quilt']:
            thickness+=interior*.004*np.sin(points[:,0]*86)*np.clip((.45-y)/.4,0,1)
    if 'foot' in region:
        # A visible sole and toe shape, using each foot's actual source surface.
        low=points[:,1].min();sole=np.clip((.04-(points[:,1]-low))/.04,0,1)
        thickness+=.008*sole
    shaped=points+normals*thickness[:,None]
    if 'foot' in region:
        # Bare toes have separate lobes and creases. A boot encloses those in
        # one toe box: fill forefoot concavities while retaining the ankle
        # seam and the heel/instep shape. This changes no topology or weights.
        import bmesh
        from mathutils import Vector
        from mathutils.bvhtree import BVHTree
        hull=bmesh.new()
        for point in shaped:hull.verts.new(point)
        bmesh.ops.convex_hull(hull,input=list(hull.verts),use_existing_faces=False)
        hull.verts.ensure_lookup_table();hull.verts.index_update()
        tree=BVHTree.FromPolygons([v.co for v in hull.verts],[[v.index for v in f.verts] for f in hull.faces])
        forward=(shaped[:,2]-shaped[:,2].min())/max(np.ptp(shaped[:,2]),1e-6)
        blend=np.clip((forward-.36)/.20,0,1)*interior
        for i in np.flatnonzero(blend):
            target,_,_,_=tree.find_nearest(Vector(shaped[i]))
            if target is not None:shaped[i]+=(np.array(target)-shaped[i])*blend[i]
        hull.free()
    return shaped,relief


def seam_rims(points,weights,faces,reference,edges):
    """Join the raised garment to the exact source seam, closing mixed-kit gaps."""
    boundary={v for edge,n in edges.items() if n==1 for v in edge}
    ordered=sorted(boundary);mapping={v:len(points)+i for i,v in enumerate(ordered)}
    rims=[]
    for face in faces:
        for a,b in zip(face,np.roll(face,-1)):
            if edges[tuple(sorted((int(a),int(b))))]==1:
                rims.extend([[b,a,mapping[a]],[b,mapping[a],mapping[b]]])
    return (np.r_[points,reference[ordered]],np.r_[weights,weights[ordered]],
            np.r_[faces,np.array(rims)],np.r_[reference,reference[ordered]],set(mapping.values()))
