#!/usr/bin/env python3
"""Build six contact sheets of the gardening kit's four inspection views."""
from pathlib import Path
import json
from PIL import Image, ImageDraw
ROOT=Path(__file__).resolve().parents[2]
ART=ROOT/'docs/art/gardening'
assets=json.loads((ART/'manifest.json').read_text())['assets']
for batch in range(6):
    sheet=Image.new('RGB',(1024,6*280),'#c7c9c1');draw=ImageDraw.Draw(sheet)
    for row,a in enumerate(assets[batch*6:(batch+1)*6]):
        for col,view in enumerate(['front','rear','side','bottom']):
            path=ART/'review'/f'{view}_{a["key"]}.png'
            if not path.exists(): raise SystemExit(f'Waiting for {path}')
            im=Image.open(path).convert('RGBA');sheet.paste(im,(col*256,row*280),im)
        draw.text((8,row*280+258),a['key'],fill='black')
    sheet.save(ART/'review'/f'sheet-{batch+1}.jpg',quality=90)
