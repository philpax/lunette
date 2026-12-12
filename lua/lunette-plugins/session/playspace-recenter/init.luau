-- Exposes runtime playspace recentering without changing world-space content or workspace placement.
local plugin = require '@lunette-plugin'
local menu = require '@lunette-contracts/menu'
local frame = require '@lunette-contracts/frame'

export type Config = {}
export type Settings = {}

-- A target, drawn white so that a renderer's tint gives it its ink.
local ICON =
  [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="7"/><circle cx="12" cy="12" r="1.5" fill="#fff"/><path d="M12 2v3M12 19v3M2 12h3M19 12h3"/></svg>]]

type Status = 'available' | 'unsupported' | 'untracked' | 'unavailable'

local function reason(status: Status): string?
  if status == 'available' then
    return nil
  elseif status == 'unsupported' then
    return 'The headset runtime does not support playspace recentering.'
  elseif status == 'untracked' then
    return 'Head tracking is unavailable.'
  else
    return 'The headset runtime is unavailable.'
  end
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/recenter',
  requires = { menu.capability, frame.capability },
  init = function(context: plugin.Context, _settings: Settings): ()
    local menuService: menu.Service = context:require(menu.capability)
    local frameService: frame.Service = context:require(frame.capability)
    local pending = false
    local registration: menu.Registration
    local function refresh(): boolean
      local status = lovr.headset.getRecenterStatus()
      registration:update {
        disabledReason = if pending then 'Playspace recenter is pending.' else reason(status) or false,
      }
      return status == 'available'
    end
    registration = menuService:register(context, {
      id = 'desktop/playspace/recenter',
      label = 'Recenter playspace',
      group = 'Session',
      icon = ICON,
      disabledReason = reason(lovr.headset.getRecenterStatus()),
      run = function(): ()
        if not context:active() or pending or not refresh() then
          return
        end
        -- Pointing finishes in one coordinate frame; the next input phase invalidates tracking before scene work.
        pending = true
        refresh()
      end,
    })
    frameService:onUpdate(context, {
      phase = 'input',
      run = function(_dt: number): ()
        if not context:active() then
          return
        end
        local requested = pending
        pending = false
        if refresh() and requested then
          lovr.headset.recenter()
          refresh()
        end
      end,
    })
  end,
}
