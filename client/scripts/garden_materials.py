"""Preserve foliage while tinting inherited petals through the ORM alpha channel.

Only the gardening kit uses this mask. Source GLBs are retained unchanged.
"""
import io
import numpy as np
from PIL import Image

FLOWERS = {'daisy','marigold','lavender','tulip','poppy','sunflower','bluebell','rose','lily','orchid','rose_hedge'}
DISPLAYS = {'bouquet','wreath','pressed_flower_frame'}

def petals(key, base, orm):
    if key not in FLOWERS | DISPLAYS: return base, orm
    image = Image.open(io.BytesIO(base)).convert('RGBA')
    rgb = np.asarray(image).copy()
    r,g,b = [rgb[:,:,i].astype(float) for i in range(3)]
    # Pigments include pale, warm and violet petals. Green vegetation and dark
    # woody surfaces stay outside the mask. Display parchment is deliberately
    # excluded by requiring a saturated flower colour in the frame.
    green = (g > r * 1.03) & (g > b * 1.08)
    bright = np.maximum.reduce([r,g,b]) > 115
    pale = (np.minimum.reduce([r,g,b]) > 145) & (np.maximum.reduce([r,g,b])-np.minimum.reduce([r,g,b]) < 65)
    pink = (r > g*1.35) & (r > 135)
    violet = (b > g*1.15) & (b > 100)
    yellow = (r > 155) & (g > 105) & (b < g*.7)
    mask = (~green & bright & (pink | violet | yellow | (pale if key != 'pressed_flower_frame' else False)))
    if key == "pressed_flower_frame": mask = pale & (np.minimum.reduce([r,g,b]) > 190) & (b > g*.88)
    # Neutral petal luminance allows all three inherited pigment loci to show.
    luminance = np.maximum.reduce([r,g,b]).astype(np.uint8)
    rgb[:,:,:3] = np.where(mask[:,:,None], luminance[:,:,None], rgb[:,:,:3])
    encoded = io.BytesIO();Image.fromarray(rgb).save(encoded,format='PNG',optimize=True)
    data = Image.open(io.BytesIO(orm)).convert('RGBA').resize(image.size,Image.Resampling.LANCZOS)
    pixels=np.array(data);pixels[:,:,3]=mask.astype(np.uint8)*255
    packed=io.BytesIO();Image.fromarray(pixels).save(packed,format='PNG',optimize=True)
    return encoded.getvalue(),packed.getvalue()
