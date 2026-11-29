#!/usr/bin/env python3
"""Stage or promote the reviewed static stone owl, with the homestead budgets."""
import argparse
from pathlib import Path
from import_homestead_models import stage, promote

ASSETS = [dict(key='stone_owl', type=498, shape='stone_owl', dimensions=[.42, .70, .36])]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    staging = commands.add_parser('stage')
    staging.add_argument('source', type=Path)
    staging.add_argument('output', type=Path)
    promotion = commands.add_parser('promote')
    promotion.add_argument('stage', type=Path)
    args = parser.parse_args()
    if args.command == 'stage':
        stage(args.source, args.output, ASSETS)
    else:
        promote(args.stage, ASSETS)


if __name__ == '__main__':
    main()
