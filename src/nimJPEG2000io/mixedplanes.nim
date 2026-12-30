## Brings the components of a tile that has both wavelets into one sample type, which `emit` asks
## for. Only a COC can make such a tile (T.800 A.6.2).

import ./[budget, channelrows, coding, grid, layout, synthesis, types]

func uses*(
    components: openArray[TileComponent], wavelet: Wavelet
): bool {.raises: [].} =
  ## Tells whether a component of the tile has this wavelet.
  result = false
  for tc in components:
    if tc.style.coding.wavelet == wavelet:
      return true

func listBytes*(components: openArray[TileComponent]): int64 {.raises: [].} =
  ## Counts the memory of the second list of planes that a tile with both wavelets keeps, one
  ## entry a component. Zero for a tile of one wavelet.
  if components.uses(wave53) and components.uses(wave97):
    int64(components.len) * sizeof(WaveScratch[int64])
  else:
    0

func emitsWhole*(components: openArray[TileComponent]): bool {.raises: [].} =
  ## Tells whether the pixels of a tile are written from int64 planes, else from float64 ones.
  ## The reversible transform needs int64. Without it float64 holds the samples of either wavelet
  ## as they are.
  not components.uses(wave97) or components[0].style.transform == ctReversible

func isCarried*(tc: TileComponent, whole: bool): bool {.raises: [].} =
  ## Tells whether `carryOver` is for this component. `whole` is what `emitsWhole` says of its tile.
  (tc.style.coding.wavelet == wave53) != whole

func carriedSamples*(window: Rect, count: var int64): J2kStatus {.raises: [].} =
  ## Counts the samples that `carryOver` holds and charges for a rebuilt `window`, of 8 bytes each.
  sampleCount(int64, window, 0, 0, window, count)

proc carryOver*[S, T: Sample](
    source: var WaveScratch[S],
    target: var WaveScratch[T],
    component: Component,
    budget: var Budget,
): J2kStatus {.raises: [].} =
  ## Moves the rebuilt samples of a component into `target`, whose sample type is the other one,
  ## as `carryRow` tells. `target` then holds them as after its own `reconstruct`, and nothing
  ## else. Both charge the same budget. `source` gives back its charge and drops its storage, so
  ## that both are held for one component at a time.
  ##
  ## Charges what `layOut` does for the window, and one work unit for each row that is walked.
  ## A window with no columns has stride 0: no row is walked, and nothing more is charged.
  ## Returns the failures of either, with `source` as it was.
  let rebuilt = source.rebuilt
  # As a component of its own without a wavelet, the window is all there is.
  result = target.layOut(rebuilt.window, 0, 0, rebuilt.window, budget)
  if result == j2Ok and target.rebuilt.stride > 0:
    let place = target.rebuilt
    var row = 0
    while result == j2Ok and row < int(place.window.y1 - place.window.y0):
      # `layOut` charged by the sample. A narrow window costs by its rows, which `maxWork` must bound too.
      result = budget.charge(costWork, 1)
      if result == j2Ok:
        let
          first = rebuilt.offset + row * rebuilt.stride
          goal = place.offset + row * place.stride
        carryRow(
          source.samples.toOpenArray(first, first + place.stride - 1),
          component,
          target.samples.toOpenArray(goal, goal + place.stride - 1),
        )
      inc row
  if result == j2Ok:
    result = source.release(budget)
    source = WaveScratch[S]()
