#!/usr/bin/env python3
"""Legacy entry point for the current bounded TCP workload harness.

Arguments match tcp_load.py. Select --local-fixture or an explicit --host;
there is no implicit production endpoint.
"""
from tcp_load import main

if __name__ == "__main__":
    main()
