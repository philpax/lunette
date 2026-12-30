-- Restores keyboard focus after workspace visibility changes.

local focus = require '@lunette-contracts/focus'
local interaction = require '@lunette-contracts/interaction'
local lunette = require '@lunette'
local panels = require '@lunette-contracts/panels'
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/workspaces'
local frame = require '@lunette-contracts/frame'

type Surface = interaction.Surface

type Hooks = {
  read reset: (preservingFocus: boolean) -> (),
  read give: (interaction.Pointer?, Surface, (lunette.Sink) -> boolean) -> boolean,
}

local workspaces = {}

local function visible(surface: Surface): boolean
  return not surface.dead and not surface.hidden
end

-- A portal or an attachment takes focus in the workspace of its owning panel.
local function member(ws: contract.Service, surface: Surface): Surface?
  local candidate: Surface? = surface
  local seen: { [Surface]: boolean } = {}
  while candidate and not seen[candidate] do
    if ws:canAssign(candidate) then
      return candidate
    end
    seen[candidate] = true
    local target = candidate.grabTarget
    candidate = candidate.above or (if target then target(candidate) else nil)
  end
  return nil
end

function workspaces.attach(context: plugin.Context, input: interaction.Service, hooks: Hooks): ()
  context:child(plugin.consumer<<{}, {}>>({
    name = 'desktop/keyboard-focus/workspaces',
    requires = { contract.capability, panels.capability, focus.capability, frame.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local ws, native = child:require(contract.capability), child:require(panels.capability)
      local keys = child:require(focus.capability)
      local active = ws:active().id
      local last: { [contract.Id]: Surface } = setmetatable({}, { __mode = 'v' }) :: any
      local fallback: focus.TargetHandle? = nil
      -- The workspace whose panels another plugin still hides after the switch, such as while they slide in. Focus goes
      -- to it once they show.
      local waiting: contract.Id? = nil
      local function giveNative(sink: lunette.Sink): boolean
        local before = fallback
        if before and not before.dead then
          before:destroy()
        end
        local target = keys:register(child, { kind = 'native', sink = sink })
        fallback = target
        return target:follow()
      end
      local function focusedSurface(): Surface?
        local surface = keys:focusedSurface()
        local sink = if surface then nil else keys:focusedSink()
        if sink then
          for _, panel in native:all() do
            if panel.source.sink == sink then
              return panel
            end
          end
        end
        return surface
      end
      local function eligible(surface: Surface, id: contract.Id): boolean
        if not visible(surface) then
          return false
        end
        local owner = member(ws, surface)
        return owner == nil or ws:isPinned(owner) or ws:memberships(owner)[id] == true
      end
      local function remember(): ()
        -- Visibility changes can withdraw focus before the workspace publishes its change. Leave the old record intact.
        if ws:active().id ~= active then
          return
        end
        local surface = focusedSurface()
        if surface and member(ws, surface) and eligible(surface, active) then
          last[active] = surface
        end
      end
      -- Gives focus to the content under the mouse, or to the workspace's last focused panel.
      local function restore(id: contract.Id): boolean
        local mouse = input:pointerOf 'mouse'
        local under = input:under('mouse', true)
        if
          under
          and under.part == 'content'
          and eligible(under.surface, id)
          and hooks.give(mouse, under.surface, giveNative)
        then
          remember()
          return true
        end
        local saved = last[id]
        if saved and member(ws, saved) and eligible(saved, id) and hooks.give(mouse, saved, giveNative) then
          remember()
          return true
        end
        return false
      end
      local function held(id: contract.Id): boolean
        for _, panel in ws:members(id) do
          if panel.hidden then
            return true
          end
        end
        return false
      end
      keys:onChanged(child, { run = remember })
      child:require(frame.capability):onUpdate(child, {
        phase = 'overlay',
        run = function(_dt: number): ()
          local id = waiting
          if id == nil then
            return
          elseif id ~= active or keys:focused() ~= nil then
            waiting = nil
          elseif not held(id) then
            waiting = nil
            restore(id)
          end
        end,
      })
      native:onHiddenChanged(child, {
        run = function(panel: panels.Panel): ()
          if panel.hidden and keys:focusedSink() == panel.source.sink then
            local target = keys:focused()
            if target then
              target:blur()
            end
          end
        end,
      })
      ws:onChanged(child, {
        run = function(): ()
          local id = ws:active().id
          local switched = id ~= active
          active = id
          local previous = keys:focused()
          local surface = if previous then focusedSurface() else nil
          if previous and surface and not eligible(surface, id) then
            previous:blur()
            previous = keys:focused()
            surface = if previous then focusedSurface() else nil
          end
          if not switched then
            remember()
            return
          end
          waiting = nil
          local preservingFocus = previous ~= nil and (surface == nil or member(ws, surface) == nil)
          hooks.reset(preservingFocus)
          if preservingFocus then
            return
          end
          if restore(id) then
            return
          end
          waiting = if held(id) then id else nil
          if previous and not previous.dead and keys:focused() == previous then
            previous:blur()
          end
        end,
      })
      remember()
    end,
  }).definition)
end

return workspaces
