"""Bounded native macOS accounting for isolated fixture process trees.

libproc CPU times use Mach ticks; cumulative child times include reaped children.
Convert with the host timebase (Apple Silicon does not use one nanosecond per tick).
RSS is deliberately conservative (shared PostgreSQL pages can be counted twice).
No process names or system-wide process enumeration are needed.
"""
import ctypes
import time


class Usage(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_ubyte * 16)] + [(name, ctypes.c_uint64) for name in (
        "user", "system", "idle_wakeups", "interrupt_wakeups", "pageins", "wired",
        "resident", "footprint", "start", "exit", "child_user", "child_system",
        "child_idle_wakeups", "child_interrupt_wakeups", "child_pageins", "child_elapsed")]


class Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


class MacResources:
    def __init__(self):
        self.proc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
        self.proc.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
        self.proc.proc_listchildpids.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_int]
        self.system = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
        self.system.mach_timebase_info.argtypes = [ctypes.POINTER(Timebase)]
        self.system.mach_timebase_info.restype = ctypes.c_int
        self.timebase = Timebase()
        if self.system.mach_timebase_info(ctypes.byref(self.timebase)) != 0 or not self.timebase.numer or not self.timebase.denom:
            raise OSError("Mach CPU timebase unavailable")
        self.system.mach_host_self.restype = ctypes.c_uint
        self.system.host_statistics.argtypes = [ctypes.c_uint, ctypes.c_int, ctypes.c_void_p,
                                                ctypes.POINTER(ctypes.c_uint)]
        self.host = self.system.mach_host_self()
        self.roots = {}

    def usage(self, pid):
        value = Usage()
        if self.proc.proc_pid_rusage(pid, 1, ctypes.byref(value)) != 0:
            raise OSError(ctypes.get_errno(), "proc_pid_rusage failed")
        return value

    def children(self, pid):
        buffer = (ctypes.c_int * 4096)()
        count = self.proc.proc_listchildpids(pid, buffer, ctypes.sizeof(buffer))
        # Unlike proc_listpids, this API returns a count of PIDs, not bytes.
        if count < 0 or count >= len(buffer):
            raise OSError("process child enumeration incomplete")
        return set(buffer[:count])

    def group(self, root):
        seen = set()
        def visit(pid):
            if pid in seen or len(seen) >= 4096:
                raise OSError("process tree changed or exceeded bound")
            seen.add(pid)
            before = self.usage(pid)
            children = self.children(pid)
            descendants = [visit(child) for child in children]
            after = self.usage(pid)
            if (before.start != after.start or children != self.children(pid)
                    or (before.child_user, before.child_system) != (after.child_user, after.child_system)):
                raise OSError("process tree changed during sample")
            if pid == root:
                if self.roots.setdefault(root, after.start) != after.start:
                    raise OSError("fixture root PID reused")
            return (after.user + after.system + after.child_user + after.child_system
                    + sum(v[0] for v in descendants),
                    after.resident + sum(v[1] for v in descendants))
        # PostgreSQL starts/reaps short-lived maintenance children. Retry the
        # entire instantaneous sample, never merge a partial tree or drop an
        # incomplete sample from the measurement window. No waiting loop.
        for _ in range(3):
            seen.clear()
            try:
                cpu, rss = visit(root)
                return {"complete": True, "cpu_seconds": cpu * self.timebase.numer / self.timebase.denom / 1e9,
                        "cpu_ticks": cpu, "cpu_timebase_numer": self.timebase.numer,
                        "cpu_timebase_denom": self.timebase.denom, "rss_bytes": rss,
                        "pss_bytes": None, "memory_method": "aggregate_rss", "processes": len(seen)}
            except OSError as error:
                reason = str(error)
        return {"complete": False, "error": reason}

    def host_ticks(self):
        ticks = (ctypes.c_uint * 4)()
        count = ctypes.c_uint(4)
        if self.system.host_statistics(self.host, 3, ticks, ctypes.byref(count)) != 0 or count.value != 4:
            raise OSError("host CPU accounting unavailable")
        return list(ticks)


def sample_macos(stop, destination, game_pid, postgres_pid):
    import json
    reader = MacResources()
    previous = None
    with destination.open("w") as output:
        while not stop.is_set():
            ticks = reader.host_ticks()
            groups = {"game": reader.group(game_pid), "postgres": reader.group(postgres_pid)}
            if previous is not None:
                deltas = [(value - old) % 2**32 for value, old in zip(ticks, previous)]
                total = sum(deltas)
                output.write(json.dumps({"timestamp_ms": time.time_ns() // 1000000,
                    "host_cpu_busy_percent": 100 * (1 - deltas[2] / total) if total else None,
                    "host_cpu_user_percent": 100 * deltas[0] / total if total else None,
                    "host_cpu_system_percent": 100 * deltas[1] / total if total else None,
                    "host_cpu_steal_percent": None, "host_cpu_iowait_percent": None,
                    "available_memory_kib": None, "swap_used_kib": None,
                    "fixture_processes": groups}) + "\n")
                output.flush()
            previous = ticks
            stop.wait(1)
