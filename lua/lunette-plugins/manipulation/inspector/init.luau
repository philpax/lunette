-- Contributes the Transform section to the panel Settings popup, which shows and edits the position, orientation, and
-- size of the popup's panel, and its content size and pixel density where it has content. Each committed edit is a
-- session of exact proposals, so it enters the undo history and snapping assists leave it unchanged. Selecting a panel
-- opens its Settings popup, which shows the section. See README.md.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local selectionContract = require '@lunette-contracts/selection'
local history = require '@lunette-contracts/history'
local frameContract = require '@lunette-contracts/frame'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local ui = require '@lunette-plugins/ui/react'
local fields = require '@self/private/fields'
local section = require '@self/private/section'

type Target = interaction.Target

export type Config = {}
export type Settings = {}

-- What a section shows of a target beyond its state: the lock, the target's life, and what it supports.
local function signature(target: Target): string
  local supports = target.supports
  return table.concat({
    fields.signature(target:state()),
    tostring(target.transformLocked),
    tostring(target.dead),
    tostring(target.resizing),
    tostring(supports.pose == true),
    tostring(supports.scale == true),
    tostring(supports.contentSize == true),
  }, ';')
end

-- The child activation that contributes the section while the UI host and the standard kinds run.
local function contribution(host: section.Host): plugin.Definition<{}>
  local Transform = section.component(host)
  return plugin.consumer<<{}, {}>>({
    name = 'desktop/inspector/section',
    requires = { uiHost.capability, uiComponents.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      ui.contribute(child, uiComponents.settingsSections, Transform, {
        components = child:require(uiComponents.capability),
      })
    end,
  }).definition
end

-- The child activation that reads the selection while a selection provider runs: it offers the section's done action,
-- and it opens the Settings popup of each target that joins the selection.
local function selected(current: { service: selectionContract.Service? }, changed: () -> ()): plugin.Definition<{}>
  return plugin.consumer<<{}, {}>>({
    name = 'desktop/inspector/selection',
    requires = { selectionContract.capability, uiComponents.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local selection: selectionContract.Service = child:require(selectionContract.capability)
      local components: uiComponents.Service = child:require(uiComponents.capability)
      local members: { [Target]: boolean } = {}
      for _, target in selection:targets() do
        members[target] = true
      end
      selection:onChanged(child, {
        run = function(): ()
          local now: { [Target]: boolean } = {}
          for _, target in selection:targets() do
            now[target] = true
            local surface = target.surface
            if not members[target] and surface and child:active() then
              components:openSettings(surface)
            end
          end
          members = now
          changed()
        end,
      })
      child:effect(function(): () -> ()
        current.service = selection
        changed()
        return function(): ()
          current.service = nil
          changed()
        end
      end)
    end,
  }).definition
end

-- The child activation that offers undo and redo while a history provider runs.
local function undoable(current: { service: history.Service? }, changed: () -> ()): plugin.Definition<{}>
  return plugin.consumer<<{}, {}>>({
    name = 'desktop/inspector/history',
    requires = { history.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local service: history.Service = child:require(history.capability)
      service:onChanged(child, { run = changed })
      child:effect(function(): () -> ()
        current.service = service
        changed()
        return function(): ()
          current.service = nil
          changed()
        end
      end)
    end,
  }).definition
end

local function init(context: plugin.Context, _settings: Settings): ()
  local service: interaction.Service = context:require(interaction.capability)
  local frames: frameContract.Service = context:require(frameContract.capability)
  local revision = ui.store<<number>>(0)
  local function changed(): ()
    revision:set(revision:get() + 1)
  end

  -- The targets that mounted sections show, with how many sections show each and what they showed.
  local watched: { [Target]: { count: number, shown: string } } = {}
  local function watch(target: Target): () -> ()
    local entry = watched[target]
    if entry then
      entry.count += 1
    else
      watched[target] = { count = 1, shown = signature(target) }
    end
    local stopped = false
    return function(): ()
      local current = watched[target]
      if stopped or current == nil then
        return
      end
      stopped = true
      current.count -= 1
      if current.count <= 0 then
        watched[target] = nil
      end
    end
  end

  frames:onUpdate(context, {
    phase = 'scene',
    -- After the owners, the sessions, and placement memory have posed and sized their panels this frame.
    order = 100,
    run = function(_dt: number): ()
      local differs = false
      for target, entry in watched do
        local shown = signature(target)
        if shown ~= entry.shown then
          entry.shown = shown
          differs = true
        end
      end
      if differs then
        changed()
      end
    end,
  })

  local selection: { service: selectionContract.Service? } = { service = nil }
  local undo: { service: history.Service? } = { service = nil }
  context:child(contribution {
    service = service,
    owner = context,
    revision = revision,
    selection = function(): selectionContract.Service?
      return selection.service
    end,
    history = function(): history.Service?
      return undo.service
    end,
    watch = watch,
  })
  context:child(selected(selection, changed))
  context:child(undoable(undo, changed))
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/inspector',
  requires = { interaction.capability, frameContract.capability },
  init = init,
}
