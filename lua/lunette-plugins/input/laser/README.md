# Controller lasers

Attaches controller input to interaction pointers and draws feedback. The laser owns the gain pipeline for every ray it produces, including a tracked hand's pinch ray: adaptive filtering, speed-based gain with convergence during fast motion, and the precision modifier. Each stage is replaceable, and a velocity-scaling stage in the manner of PRISM is an alternative to speed-based gain. The pipeline applies to ray pointing and to grabs beyond arm's reach, and the drawn ray is the effective ray, so the ray that the user sees is the ray that picks. It covers only the rays that the laser produces; the [mouse pointer](../mouse-pointer/README.md) applies its own gains and owns the mouse precision modifier. [Gain and filtering](../../../../docs/development/ui/manipulation.md#gain-and-filtering) records the design, and headset trials record the tuned constants with this plugin.

The pipeline does not delay buttons or grabs. Trigger lock stabilizes a hit during a pull; moving beyond its bounds releases the lock until the next pull. A pull that begins on a drag control, such as a slider or an angle dial, leaves the ray live for the whole pull, because holding it still would fight the drag.

Over another application's scene, a beam draws only while it hovers a surface, holds a grab, or holds a button, and fades out when it stops; `overlayBeam = 'always'` keeps idle beams. A hidden beam still aims, so it appears as soon as it reaches content. On OpenXR, its input also reaches the application beneath, as every overlay input does.

Each hand creates its own seat unless an attachment supplies one. Both hands must name the same seat to share keyboard and pointer authority. Replacing the draw callback also replaces drag-icon drawing.

[Options](config.luau) · [Contract](../../../lunette-contracts/laser.luau) · [Bindings](../../../../docs/users/bindings/laser.md) · [Desktop consumer](../hand-pointers/README.md)
