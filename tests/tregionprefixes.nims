# The optimizer for this file alone, as in tcountprefixes.nims: thousands of decodes in a debug
# build. --opt:speed keeps every check (bounds, overflow, nil) on.
switch("opt", "speed")
