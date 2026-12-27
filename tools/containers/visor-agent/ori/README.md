# Ori, in Visor's agent image

OpenRouter's Ori (`ori claude`, `ori codex`), as OpenRouter releases it:
0.20.5, build 7dddde5b, for Linux on arm64, from
https://github.com/OpenRouterLabs/ori-releases/releases/tag/cli-0.20.5-7dddde5b

Copyright 2026 OpenRouter, under the Apache License 2.0 (`LICENSE`, and its
`NOTICE`, both that release's own). The program bundles third-party parts,
which stay under their own licenses; its NOTICE says so without listing
them. For what they are, ask of that release, not of Visor.

The image takes it by its SHA-256, as downloaded and as unpacked
(`../Dockerfile`, the stage `ori`), never by its install script. Its usage
reports, its updates and its look for updates are off for everything that
runs in the image.
