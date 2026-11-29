"""Bound construction geometry for the modular wardrobe.

Belts, straps and overlapping lames are closed, skinned strips sampled from the
fitted shell. They are independent surface islands, as real buckles and leather
straps are, but inherit the body's interpolated weights rather than rigidly
following the root. No change to underlying coverage or the shared seam loops.
"""
import numpy as np


def construction(points, weights, faces, design):
    if design.get('anatomical_glove'):
        from wardrobe_gloves import glove_construction
        return glove_construction(points,weights,faces,design)
    region=design['region'];kind=design['material']
    if not design.get('construction'):return points,weights,faces,np.zeros(len(points))
    base_p=points.copy();base_w=weights.copy();base_f=faces.copy()
    p=list(points);w=list(weights);f=list(faces);materials=[0.]*len(points)
    low,high=points.min(0),points.max(0)

    def section(value,axis,segments):
        axes=[i for i in range(3) if i!=axis];hits=[]
        for face in base_f:
            for a,b in zip(face,np.roll(face,-1)):
                da=base_p[a,axis]-value;db=base_p[b,axis]-value
                if da*db<0:
                    t=da/(da-db);hits.append((base_p[a]*(1-t)+base_p[b]*t,base_w[a]*(1-t)+base_w[b]*t))
        if len(hits)<3:return None
        centre=np.mean([v[0] for v in hits],axis=0)
        # Closed garment surfaces can include an inner seam return. Keep the
        # outer crossing for duplicate angles, never bridge into that return.
        samples={}
        for pos,weight in hits:
            d=pos[axes]-centre[axes];angle=np.arctan2(d[1],d[0]);key=round(float(angle),6)
            if key not in samples or np.linalg.norm(d)>np.linalg.norm(samples[key][0][axes]-centre[axes]):samples[key]=(pos,weight)
        angles=np.array(sorted(samples));values=[samples[a] for a in angles]
        result=[]
        for angle in np.linspace(-np.pi,np.pi,segments,endpoint=False):
            right=np.searchsorted(angles,angle)%len(angles);left=(right-1)%len(angles)
            a,b=angles[left],angles[right]
            if b<=a:b+=2*np.pi
            aa=angle+2*np.pi if angle<a else angle;t=(aa-a)/(b-a)
            pos=values[left][0]*(1-t)+values[right][0]*t
            weight=values[left][1]*(1-t)+values[right][1]*t
            radial=pos-centre;radial[axis]=0;radial/=max(np.linalg.norm(radial),1e-8)
            result.append((pos,weight,radial))
        return result

    def band(fraction,width,offset,material=1,segments=24,axis=1):
        # Polygon chords can otherwise cut through a convex sleeve/boot even
        # when every sampled crossing lies on the surface. Reserve clearance
        # for the low-poly strip between samples as well as at its vertices.
        offset=max(offset,.009)
        centre=low[axis]+(high[axis]-low[axis])*fraction
        sections=[section(centre-width/2,axis,segments),section(centre+width/2,axis,segments)]
        if any(s is None for s in sections):return
        start=len(p)
        for radial_offset,s in [(offset,sections[0]),(offset,sections[1]),(-.0015,sections[0]),(-.0015,sections[1])]:
            for pos,weight,radial in s:p.append(pos+radial*radial_offset);w.append(weight);materials.append(material)
        for a,b in [(0,1),(1,3),(3,2),(2,0)]:
            for i in range(segments):
                j=(i+1)%segments;v=[start+a*segments+i,start+a*segments+j,start+b*segments+j,start+b*segments+i]
                triangles=[[v[0],v[1],v[2]],[v[0],v[2],v[3]]]
                f.extend([triangle[::-1] for triangle in triangles] if axis==1 else triangles)

    def box(centre,size,weight,material):
        start=len(p)
        for x,y,z in [(-1,-1,-1),(1,-1,-1),(1,1,-1),(-1,1,-1),(-1,-1,1),(1,-1,1),(1,1,1),(-1,1,1)]:
            p.append(centre+np.array([x,y,z])*size/2);w.append(weight.copy());materials.append(material)
        for q in [(0,3,2,1),(4,5,6,7),(0,1,5,4),(2,3,7,6),(1,2,6,5),(3,0,4,7)]:
            f.extend([[start+q[0],start+q[1],start+q[2]],[start+q[0],start+q[2],start+q[3]]])

    def cuirass_panel(front):
        # A coarse, deliberately smooth loft keeps cloth folds out of a formed
        # steel breast/back plate. Its edge returns give it actual thickness.
        columns=15;rows=7;start=len(p);samples=[]
        for row in range(rows):
            y=low[1]+(high[1]-low[1])*(.38+.50*row/(rows-1))
            ring=section(y,1,144)
            if ring is None:return
            for col in range(columns):
                t=col/(columns-1);angle=np.pi*(.12+.76*t)*(1 if front else -1)
                sample=ring[round((angle+np.pi)/(2*np.pi)*144)%144]
                pos,weight,radial=sample;pos=pos.copy()
                # Convex breast profile and a modest medial keel. The back is
                # flatter, so it reads as a separately forged plate.
                relief=(.014 if front else .006)*np.sin(t*np.pi)*np.sin(row/(rows-1)*np.pi)
                pos[2]+=(1 if front else -1)*relief
                samples.append((pos,weight,radial))
        for offset in [.011,.003]:
            for pos,weight,radial in samples:p.append(pos+radial*offset);w.append(weight);materials.append(3.)
        surface=rows*columns
        def quad(a,b,c,d,reverse=False):
            triangles=[[a,b,c],[a,c,d]]
            f.extend([triangle[::-1] for triangle in triangles] if reverse else triangles)
        for row in range(rows-1):
            for col in range(columns-1):
                a=start+row*columns+col;b=a+1;c=b+columns;d=a+columns
                quad(a,b,c,d,front);quad(a+surface,b+surface,c+surface,d+surface,not front)
        perimeter=list(range(columns))+[r*columns+columns-1 for r in range(1,rows)]+list(range(surface-2,surface-columns-1,-1))+[r*columns for r in range(rows-2,0,-1)]
        for a,b in zip(perimeter,perimeter[1:]+perimeter[:1]):quad(start+a,start+a+surface,start+b+surface,start+b,front)

    if region=='head':
        band(.58,.015,.0025,3 if kind=='plate' else 4,16)
        if kind=='plate':
            # A narrow nasal guard gives the helmet a purposeful silhouette
            # while the eyes, cheeks and beard remain exposed.
            crown=section(low[1]+(high[1]-low[1])*.58,1,48)
            if crown:
                pos,weight,_=max(crown,key=lambda v:v[0][2]);pos=pos.copy()
                box(pos+np.array([0,-.037,.006]),np.array([.013,.079,.009]),weight,3)
    elif region=='torso':
        belt=.34 if kind=='plate' else .37
        band(belt,.041,.005,segments=36)
        y=low[1]+(high[1]-low[1])*belt
        # Buckle and leather tongue on the front. The exact source surface is
        # sampled, so a replacement body moves both fittings with its chest.
        section_points=section(y,1,72)
        if section_points:
            front=min(section_points,key=lambda v:abs(v[0][0]-.026)+(high[2]-v[0][2])*.5)
            pos,weight,_=front;pos=pos.copy();pos[2]+=.009
            for dx,dy,sx,sy in [(-.025,0,.006,.054),(.025,0,.006,.054),(0,-.024,.05,.006),(0,.024,.05,.006)]:
                box(pos+np.array([dx,dy,.002]),np.array([sx,sy,.006]),weight,2)
            box(pos+np.array([0,0,.007]),np.array([.039,.004,.004]),weight,2)
        if kind=='plate':
            cuirass_panel(True);cuirass_panel(False)
            for level in [.095,.175,.255]:band(level,.035,.008,3,32)
    elif 'arm' in region:
        if kind=='plate':
            for level in [.77,.875]:band(level,.035,.010,3,20)
            band(.22,.024,.004,1,20)
        elif kind=='leather':
            for level in [.18,.62]:band(level,.024,.003,1,20)
        else:band(.08,.019,.002,4,20)
    elif 'leg' in region:
        if kind=='plate':
            band(.34,.025,.005,1,24);band(.70,.025,.005,1,24)
            band(.46,.032,.008,3,24)
        elif kind=='leather':band(.42,.025,.003,1,24)
    elif 'hand' in region:band(.87,.019,.003,3 if kind=='plate' else 1,16)
    elif 'foot' in region:
        band(.09,.022,.006,1,28)
        band(.8,.022,.003,1,20)
        if kind=='plate':
            for level in [.57,.74]:band(level,.027,.004,3,20,axis=2)
    return np.array(p),np.array(w),np.array(f),np.array(materials)
