# The optimizer for this file alone: in a debug build its prefixes take about 150 s of CPU, and the
# runner stops a file at 300 s. --opt:speed keeps every check (bounds, overflow, nil) on.
switch("opt", "speed")
