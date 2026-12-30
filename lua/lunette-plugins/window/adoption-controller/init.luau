-- Adopts eligible windows as panels with configured default tags, opens an application's later windows in front of the
-- window they came from, and remembers hand-placed poses.
local plugin = require '@lunette-plugin'
local adoption = require '@lunette-contracts/adoption'
local config = require '@self/config'
local origin = require '@self/private/origin'
local poseMemory = require '@self/private/pose-memory'

export type Config = config.Config
export type Settings = config.Settings

local required: plugin.Declaration = { adoption.capability }

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/adoption',
  requires = required,
  schema = config.schema,
  init = function(context: plugin.Context, settings: Settings): ()
    local service: adoption.Service = context:require(adoption.capability)
    -- Both are children, so a drops or panels outage leaves adoption running. Their rule sources register before the
    -- start resolves the first window.
    context:child(poseMemory)
    if settings.atOrigin then
      origin.attach(context, settings.originGap)
    end
    service:start(context, { defaults = { tags = settings.tags }, filter = settings.filter })
  end,
}
