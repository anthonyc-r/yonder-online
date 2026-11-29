"""Post-warm-up server percentiles from bounded cumulative histograms."""
import math


def latency_window(samples, window):
    selected = [s for s in samples if window["start_unix_ms"] <= s["timestamp_ms"] <= window["end_unix_ms"]]
    if len(selected) < 2:
        return {"available": False}
    result = {"available": False, "seconds": (selected[-1]["timestamp_ms"]-selected[0]["timestamp_ms"])/1000}
    for name in ("input_to_simulation", "action_request"):
        histograms = [s.get("latency_histograms", {}).get(name) for s in selected]
        if any(not isinstance(h, dict) for h in histograms):
            return result
        try:
            decoded = []
            for histogram in histograms:
                bins = dict(histogram["buckets"])
                valid_bounds = set(range(250, 100001, 250)) | set(range(105000, 1000001, 5000)) | {"infinity"}
                if (type(histogram["count"]) is not int or histogram["count"] < 0
                        or len(bins) != len(histogram["buckets"]) or not bins.keys() <= valid_bounds
                        or any(type(v) is not int or v < 0 for v in bins.values())
                        or sum(bins.values()) != histogram["count"]):
                    return result
                decoded.append(bins)
            for old, new in zip(decoded, decoded[1:]):
                if any(new.get(k, 0) < value for k, value in old.items()):
                    return result  # A restart cannot masquerade as a measurement interval.
            bins = {k: value-decoded[0].get(k, 0) for k, value in decoded[-1].items()}
            count = sum(bins.values())
            percentiles = {"count": count}
            for percentile in (95, 99):
                threshold, cumulative = math.ceil(count*percentile/100), 0
                lower = 0
                # Include empty bins: a quantile interval is the actual bin width,
                # not the gap from the preceding populated bin.
                for upper in sorted(v for v in valid_bounds if isinstance(v, int)) + ["infinity"]:
                    cumulative += bins.get(upper, 0)
                    if count and cumulative >= threshold:
                        percentiles[f"p{percentile}_ms"] = upper/1000 if upper != "infinity" else None
                        percentiles[f"p{percentile}_lower_ms"] = lower/1000
                        break
                    lower = upper
                else:
                    percentiles[f"p{percentile}_ms"] = None
                    percentiles[f"p{percentile}_lower_ms"] = None
            result[name] = percentiles
        except (KeyError, TypeError, ValueError):
            return result
    result["available"] = result["seconds"] > 0
    return result
