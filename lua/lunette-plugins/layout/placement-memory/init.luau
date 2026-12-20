-- Remembers where the user leaves each surface that declares a placement key: a drop saves its pose and size, and a
-- surface that has its key the first time it is offered in an activation returns there. A surface that gains a key
-- later is saved when dropped but not moved, so an owner can key a panel as the user tears it off. Poses are relative
-- to the workspace frame, because surface poses are.
local plugin = require '@lunette-plugin'
local drops = require '@lunette-contracts/drops'
local frame = require '@lunette-contracts/frame'
local surfaces = require '@lunette-contracts/surfaces'
local vocabulary = require '@lunette-contracts/vocabulary'
local logging = require '@lunette-plugins/diagnostics/desktop-logging'
local config = require '@self/config'
local memory = require '@self/private/memory'

export type Config = config.Config
export type Settings = config.Settings

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/placement-memory',
  schema = config.schema,
  requires = { drops.capability, frame.capability, surfaces.capability },
  init = function(context: plugin.Context, settings: Settings): ()
    local dropService: drops.Service = context:require(drops.capability)
    local frameService: frame.Service = context:require(frame.capability)
    local surfaceService: surfaces.Service = context:require(surfaces.capability)
    -- Placements from a later format are neither applied nor overwritten, so a later lunette keeps them.
    local newer = settings.placements.format > config.FORMAT
    if newer then
      logging.report(
        `placement memory: the saved placements are format {settings.placements.format}, and this lunette writes `
          .. `format {config.FORMAT}, so they are left alone`,
        'warn'
      )
    end
    -- A later format's entries are unvalidated, and it need not hold entries at all, so none of it is read.
    local placed = (if newer then {} else table.clone(settings.placements.entries)) :: { [string]: config.Placement }
    local function lookup(key: string): config.Placement?
      return placed[key] or if newer then nil else settings.placed[key]
    end
    -- Surfaces already offered in this activation, so later frames leave them where they are.
    local seen: { [vocabulary.Surface]: true } = setmetatable({}, { __mode = 'k' }) :: any
    dropService:onDropped(context, {
      run = function(drop: drops.Drop): ()
        local surface = drop.surface
        local key = surface.placementKey
        if not key or surface.dead or newer or not context:active() then
          return
        end
        local placement = memory.capture(surface)
        if placement then
          placed[key] = placement
          context:save { placements = { format = config.FORMAT, entries = table.clone(placed) } }
        end
      end,
    })
    -- Surfaces are offered before this update, and the frame draws after it, so a restored surface never shows at its
    -- owner's pose first.
    frameService:onUpdate(context, {
      phase = 'scene',
      order = 0,
      run = function(_dt: number): ()
        for _, surface in surfaceService:all() do
          if not seen[surface] and not surface.dead then
            seen[surface] = true
            local key = surface.placementKey
            local placement = if key then lookup(key) else nil
            if placement then
              memory.apply(surface, placement)
            end
          end
        end
      end,
    })
  end,
}
