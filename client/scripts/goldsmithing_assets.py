"""Local orientation/fitting of the approved T2 source batch; no paid calls."""
import numpy as np

def orient(key, positions, normals):
    rotation=np.eye(3)
    if key=='jewelry_ring': rotation=np.array([[1,0,0],[0,0,-1],[0,1,0]])
    if key=='cut_gem': rotation=np.array([[1,0,0],[0,0,1],[0,-1,0]])
    if key in ('jewelry_ring','necklace','bracelet','crown','sceptre','goblet','ornate_chair'):
        rotation=np.diag([-1,1,-1])@rotation
    return positions@rotation.T,normals@rotation.T

def fit(key,positions,normals):
    if key=='necklace':
        # The source's flat display chain becomes a drape: collar at the back,
        # pendant on the chest. Preserve UVs and adjust normals by the Jacobian.
        h=positions[:,1].max();t=positions[:,1]/h
        positions[:,2]-=.30*(1-t*t)
        normals[:,1]-=normals[:,2]*(.60*t/h)
        positions[:,[0,2]]-=(positions[:,[0,2]].min(0)+positions[:,[0,2]].max(0))/2
    return positions,normals
