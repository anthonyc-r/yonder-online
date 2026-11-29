"""Regression: metal base colour must not be multiplied by its diffuse share."""
import sys,tempfile
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import bpy,numpy as np
from fit_wearable import bake
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.mesh.primitive_plane_add(size=2);obj=bpy.context.object
mat=bpy.data.materials.new('Metal colour test');mat.use_nodes=True
shader=mat.node_tree.nodes['Principled BSDF'];shader.inputs['Base Color'].default_value=(.3,.4,.5,1)
shader.inputs['Metallic'].default_value=.95;obj.data.materials.append(mat)
with tempfile.TemporaryDirectory() as folder:
 path=Path(folder)/'metal.png';bake(obj,64,'albedo',path)
 loaded=bpy.data.images.load(str(path),check_existing=False)
 pixels=np.array(loaded.pixels[:]).reshape(64,64,4)
 expected=1.055*np.power([.3,.4,.5],1/2.4)-.055 # exported sRGB colour atlas
 assert np.allclose(pixels[32,32,:3],expected,atol=.006),f'Metal base colour was darkened: {pixels[32,32,:3]}'
 assert shader.inputs['Metallic'].default_value>.94,'Bake changed material metallic response'
 assert mat.node_tree.nodes['Material Output'].inputs['Surface'].links[0].from_node==shader,'Bake did not restore the surface shader'
 print('PASS metal base colour and surface restoration')
