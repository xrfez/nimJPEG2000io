# Standalone example pictures

Each source is a binary PPM with the header `P6\nWIDTH HEIGHT\n255\n` followed by
the RGB bytes `32, 96, 160` repeated once per pixel. Encode each with
`opj_compress -i input.ppm -o OUTPUT` and the options below.

| Output | Source size | Extra options |
| --- | --- | --- |
| `example-preview.jp2` | 512 × 256 | `-n 3 -t 256,128` |
| `example-large.jp2` | 600 × 600 | |
| `example-over-limit.jp2` | 4001 × 3000 | |
