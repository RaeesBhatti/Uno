# Commerce fixture image generator

The product images in `../images/` are original artwork. Each one is authored
as an SVG document in `generate-images.mjs` (shapes, gradients, SVG filter
lighting and `feTurbulence` material texture) and rasterized to PNG with
[sharp](https://sharp.pixelplumbing.com/). No third-party product photography
was downloaded, traced or used as input.

Output is deterministic: the only noise source is `feTurbulence` with fixed
seeds, and rendering runs serially. Re-running the generator with the same
`sharp` version reproduces the same bytes.

## Install

```sh
cd examples/commerce/fixtures/tools
npm ci
```

`sharp` is pinned to exactly `0.34.5` in `package.json` and
`package-lock.json`. It loads its prebuilt platform binary
(`@img/sharp-<platform>`), so its own install script is not required.

## Regenerate

```sh
cd examples/commerce/fixtures/tools
node generate-images.mjs --out ../images
```

`--out` is required. The generator refuses to write into a directory that
contains files outside its manifest, and it fails if any image has the wrong
size, lacks an alpha channel, touches the margin, renders empty or exceeds
2 MB.
