#!/usr/bin/env python3
"""Round-trip/pose regressions: python -m unittest discover -s client/scripts -p test_model_conversion.py"""
import copy
import io
import json
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

import convert_model as c

ROOT = Path(__file__).resolve().parents[1]


def image_bytes(colour):
    stream = io.BytesIO()
    Image.new('RGBA', (2, 2), colour).save(stream, format='PNG')
    return stream.getvalue()


def fixture(animated=True):
    vertices = np.zeros(3, c.VERTEX)
    vertices['p'] = [[-1,0,0], [1,0,0], [0,2,0]]
    vertices['n'] = [0,0,1]; vertices['uv'] = [[0,0], [1,0], [.5,1]]
    mesh = dict(flags=3, vertices=vertices, indices=np.array([0,1,2], dtype='<u4'), bones=[], clips=[],
                texture=image_bytes((100,120,160,255)))
    if animated:
        vertices['j'] = [0,1,0,0]; vertices['w'] = [.3,.7,0,0]
        root = c.IDENTITY.copy(); root[:3] = [.2,.3,.4]
        root[3:7] = [0,0,np.sin(.2),np.cos(.2)]
        child = c.IDENTITY.copy(); child[:3] = [0,1,0]; child[7:] = [1.1,1.1,1.1]
        mesh['bones'] = [dict(name='root', parent=-1, reserved=7, trs=root),
                         dict(name='tip', parent=0, reserved=9, trs=child)]
        keys = np.tile(np.r_[0,c.IDENTITY], (3,1))
        keys[:,0] = [0,.4,1.25]; keys[:,1] = [0,.5,-.25]
        keys[:,4:8] = [[0,0,0,1], [0,np.sin(.4),0,np.cos(.4)], [0,np.sin(.8),0,np.cos(.8)]]
        mesh['clips'] = [dict(name='wave', duration=1.5, tracks=[dict(bone=1,reserved=11,keys=keys)])]
    return mesh


def yms_pose(mesh, clip_index, t):
    """Evaluate the runtime's bind + local-delta convention independently."""
    clip = mesh['clips'][clip_index]
    nodes = []
    for index, bone in enumerate(mesh['bones']):
        value = bone['trs'].copy()
        track = next((x for x in clip['tracks'] if x['bone'] == index), None)
        if track:
            k = track['keys']; times = k[:,0]
            value[:3] += c.sample(times,k[:,1:4],t,False,'LINEAR')
            value[3:7] = c.multiply(value[3:7],c.sample(times,k[:,4:8],t,True,'LINEAR'))
            value[7:] *= c.sample(times,k[:,8:],t,False,'LINEAR')
        nodes.append(c.as_node(value))
    for i,b in enumerate(mesh['bones']):
        if b['parent'] >= 0:
            nodes[b['parent']].setdefault('children',[]).append(i)
    worlds = c.hierarchy(nodes)[1]; bind = c.validate(mesh)
    return np.array([m @ np.linalg.inv(b) for m,b in zip(worlds,bind)])


def gltf_pose(doc, blob, clip_index, t):
    """Evaluate standard glTF channels and inverse binds, not Yonder metadata."""
    nodes = copy.deepcopy(doc['nodes']); clip = doc['animations'][clip_index]
    for channel in clip['channels']:
        sampler = clip['samplers'][channel['sampler']]; target = channel['target']
        times = c.accessor(doc,blob,sampler['input']).ravel()
        values = c.accessor(doc,blob,sampler['output'])
        nodes[target['node']][target['path']] = c.sample(times, values, t, target['path']=='rotation', 'LINEAR')
    worlds = c.hierarchy(nodes)[1]; skin = doc['skins'][0]
    inverse = c.accessor(doc,blob,skin['inverseBindMatrices']).reshape(-1,4,4).transpose(0,2,1)
    return np.array([worlds[n] @ b for n,b in zip(skin['joints'],inverse)])


class ModelConversionTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source = self.root/'model_test.yms'; self.glb = self.root/'model_test.glb'
        self.output = self.root/'stage'/'model_test.yms'

    def export(self, animated=True):
        mesh = fixture(animated)
        self.source.write_bytes(c.yms_bytes(mesh))
        c.export_model(self.source,self.glb)
        return mesh

    def edit_glb(self, edit):
        _,doc,blob = c.read_glb(self.glb)
        glb = c.Glb(); glb.doc = doc; glb.blob = bytearray(blob)
        edit(glb)
        self.glb.write_bytes(glb.bytes())

    def test_static_geometry_and_materials(self):
        source = fixture(False); self.source.write_bytes(c.yms_bytes(source))
        normal, orm = image_bytes((128,128,255,255)), image_bytes((230,150,90,255))
        (self.root/'n.png').write_bytes(normal); (self.root/'m.png').write_bytes(orm)
        row = dict(key='test',type=99,mesh=self.source.name,normal='n.png',orm='m.png',
                   metallic=.4,roughness=.7,normal_scale=.8,sail_panels=[dict(bone=0)])
        (self.root/'model-manifest.json').write_text(json.dumps([row]))
        c.export_model(self.source,self.glb)
        result = c.import_model(self.glb,self.output)
        np.testing.assert_array_equal(result['vertices'],source['vertices'])
        np.testing.assert_array_equal(result['indices'],source['indices'])
        self.assertEqual(self.output.read_bytes(),self.source.read_bytes())
        self.assertEqual((self.output.parent/'model_test_normal.png').read_bytes(),normal)
        self.assertEqual((self.output.parent/'model_test_orm.png').read_bytes(),orm)
        meta = json.loads(self.output.with_suffix('.model.json').read_text())
        for k in ('type','key','metallic','roughness','normal_scale','sail_panels'):
            self.assertEqual(meta[k],row[k])

    def test_hierarchical_animation_matches_standard_gltf_and_runtime(self):
        source = self.export()
        _,doc,blob = c.read_glb(self.glb)
        result = c.import_model(self.glb,self.output)
        self.assertEqual([b['parent'] for b in result['bones']],[-1,0])
        self.assertEqual(result['bones'][1]['reserved'],9)
        self.assertEqual(result['clips'][0]['tracks'][0]['reserved'],11)
        self.assertEqual(result['clips'][0]['duration'],1.5)
        for t in np.linspace(0,1.5,19):
            expected = yms_pose(source,0,t)
            np.testing.assert_allclose(gltf_pose(doc,blob,0,t),expected,atol=2e-6)
            np.testing.assert_allclose(yms_pose(result,0,t),expected,atol=2e-6)

    def test_edits_and_retained_sidecar(self):
        self.export(False)
        def edit(glb):
            glb.doc.pop('extras')
            glb.doc['nodes'][0]['translation'] = [2,3,4]
            attrs = glb.doc['meshes'][0]['primitives'][0]['attributes']
            p = c.accessor(glb.doc,glb.blob,attrs['POSITION']); p[2,1]=7
            attrs['POSITION'] = glb.array(p,'VEC3',target=34962)
        self.edit_glb(edit)
        result = c.import_model(self.glb,self.output)
        np.testing.assert_array_equal(result['vertices']['p'][2],[2,10,4])
        self.assertEqual(result['flags'],3)

    def test_animation_edits_are_used(self):
        self.export()
        def edit(glb):
            s = glb.doc['animations'][0]['samplers'][0]
            values = c.accessor(glb.doc,glb.blob,s['output']); values[:,0] += 2
            s['output'] = glb.array(values,'VEC3')
        self.edit_glb(edit)
        result = c.import_model(self.glb,self.output)
        np.testing.assert_allclose(result['clips'][0]['tracks'][0]['keys'][:,1],[2,2.5,1.75],atol=1e-6)

    def test_existing_importer_preserve_mode_skips_slot_fitting(self):
        from import_item_models import import_preserved_model
        source = self.export(False)
        asset = dict(key='test', type=123, shape='wall', dimensions=[100,200,300])
        row = import_preserved_model(self.glb,asset,self.output.parent)
        result = c.read_yms(self.output)
        np.testing.assert_array_equal(result['vertices'],source['vertices'])
        self.assertEqual(row['dimensions'],[100,200,300])
        self.assertEqual(row['type'],123)
        self.assertTrue((self.output.parent/row['normal']).exists())
        self.assertTrue((self.output.parent/row['orm']).exists())

    def test_editor_reorders_joints_and_clips(self):
        source = self.export()
        def edit(g):
            skin = g.doc['skins'][0]
            skin['joints'].reverse()
            inverse = c.accessor(g.doc,g.blob,skin['inverseBindMatrices'])
            skin['inverseBindMatrices'] = g.array(inverse[::-1],'MAT4')
            attrs = g.doc['meshes'][0]['primitives'][0]['attributes']
            joints = c.accessor(g.doc,g.blob,attrs['JOINTS_0'])
            attrs['JOINTS_0'] = g.array(1-joints,'VEC4',5121,34962)
        self.edit_glb(edit)
        result = c.import_model(self.glb,self.output)
        self.assertEqual([b['name'] for b in result['bones']],['root','tip'])
        np.testing.assert_allclose(yms_pose(result,0,.71),yms_pose(source,0,.71),atol=2e-6)

    def test_reflection_reverses_winding(self):
        self.export(False)
        self.edit_glb(lambda g:g.doc['nodes'][0].update(scale=[-2,1,1]))
        result = c.import_model(self.glb,self.output)
        np.testing.assert_array_equal(result['indices'],[0,2,1])
        np.testing.assert_array_equal(result['vertices']['p'][0],[2,0,0])

    def test_rejects_unsupported_before_writing(self):
        self.export()
        self.edit_glb(lambda g:g.doc['animations'][0]['samplers'][0].update(interpolation='STEP'))
        with self.assertRaisesRegex(ValueError,'LINEAR'):
            c.import_model(self.glb,self.output)
        self.assertFalse(self.output.parent.exists())

    def test_rejects_mismatched_bind_pose(self):
        self.export()
        self.edit_glb(lambda g:g.doc['nodes'][1].update(translation=[10,0,0]))
        with self.assertRaisesRegex(ValueError,'bind'):
            c.import_model(self.glb,self.output)

    def test_no_partial_overwrite_on_collision(self):
        self.export(False)
        self.output.parent.mkdir()
        self.output.with_suffix('.model.json').write_text('sentinel')
        with self.assertRaisesRegex(ValueError,'Output exists'):
            c.import_model(self.glb,self.output)
        self.assertFalse(self.output.exists())
        self.assertEqual(self.output.with_suffix('.model.json').read_text(),'sentinel')

    def test_invalid_yms(self):
        self.source.write_bytes(b'YMS1')
        with self.assertRaisesRegex(ValueError,'Truncated'):
            c.read_yms(self.source)
        mesh = fixture(); mesh['bones'][0]['parent']=1
        with self.assertRaisesRegex(ValueError,'Cyclic'):
            c.yms_bytes(mesh)

    def test_shipped_static_animated_and_avatar(self):
        for name in ('model_chair','model_horse','player','worn_243','pine_lod0'):
            with self.subTest(name=name):
                source = ROOT/'assets'/(name+'.yms')
                original = c.read_yms(source)
                c.export_model(source,self.glb,force=True)
                result = c.import_model(self.glb,self.output,force=True)
                for field in ('p','n','uv'):
                    np.testing.assert_array_equal(result['vertices'][field],original['vertices'][field])
                for joint in range(len(original['bones'])):
                    expected = np.sum(original['vertices']['w']*(original['vertices']['j']==joint),axis=1)
                    actual = np.sum(result['vertices']['w']*(result['vertices']['j']==joint),axis=1)
                    np.testing.assert_allclose(actual,expected,atol=1e-7)
                self.assertEqual(result['texture'],original['texture'])
                self.assertEqual([b['name'] for b in result['bones']],[b['name'] for b in original['bones']])
                _,doc,blob = c.read_glb(self.glb)
                for i,clip in enumerate(original['clips']):
                    for t in (0,clip['duration']*.371,clip['duration']):
                        expected = yms_pose(original,i,t)
                        np.testing.assert_allclose(gltf_pose(doc,blob,i,t),expected,atol=1e-5)
                        np.testing.assert_allclose(yms_pose(result,i,t),expected,atol=1e-5)


if __name__ == '__main__':
    unittest.main()
