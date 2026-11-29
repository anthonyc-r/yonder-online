#!/usr/bin/env python3
"""Stage reviewed hand-specific designs without changing the shared builder."""
import argparse,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import build_fitted_equipment as builder
from wardrobe_gloves import install_hooks
from wearable_assets import LIMITS
if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    for name in ['avatar','profile','designs','output']:p.add_argument('--'+name,type=Path,required=True)
    p.add_argument('--only',type=int,nargs='+')
    a=p.parse_args(sys.argv[sys.argv.index('--')+1:]);install_hooks(builder)
    LIMITS[4]=LIMITS[5]=1500
    builder.build(a.avatar,a.profile,a.designs,a.output,a.only)
