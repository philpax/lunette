-- Decides where the keyboard goes from what lies under the mouse cursor. Moving the cursor onto a panel's content gives
-- the panel keyboard focus. A panel's frame, which its titlebar and handles belong to, is no focus: while the cursor is on
-- one, the keys are lunette's and the focused panel keeps its focus. A monitor mirror's content gives the keys and the
-- mouse to the host desktop, and takes them back when the cursor leaves it. See README.md.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local focusContract = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local lunette = require '@lunette'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local registrations = require '@lunette-plugins/input/binding-registrations'
local config = require '@self/config'
local opening = require '@self/private/opened'
local workspaces = require '@self/private/workspaces'

type Surface = interaction.Surface
type Pointer = interaction.Pointer

export type Config = config.Config
export type Settings = config.Settings

-- `focused` is whether anything has the keys.
local function specs(focused: () -> boolean): { bindings.Spec }
  return {
    {
      name = 'clear-focus',
      title = 'Clear keyboard focus',
      description = 'Ends the keyboard focus that the mouse gave a panel.',
      context = 'always',
      offered = focused,
      keyboardMouse = {
        label = 'Primary click on empty space',
        inputs = { { kind = 'mouse', controls = { 'primary' }, surfaces = { 'empty' } } },
      },
    },
  }
end

-- Whether the surface is a monitor mirror whose content sends input to the host desktop.
local function mirrors(surface: Surface): boolean
  local sinkOf = surface.sink
  local sink = if surface.kind == 'monitor' and not surface.locked and sinkOf then sinkOf(surface) else nil
  return sink ~= nil and not sink.dead and sink.domain == 'host'
end

local function init(context: plugin.Context, settings: Settings): ()
  local service: interaction.Service = context:require(interaction.capability)
  local focus: focusContract.Service = context:require(focusContract.capability)
  local frames: frame.Service = context:require(frame.capability)
  local follows = settings.rule == 'follow'
  -- The panels that the mouse moved onto and that took the keys, the latest last. Frames, empty space, and panels that
  -- take no keys leave no trace here.
  local trail: { Surface } = {}
  -- The target that the mouse gave focus to, by moving or by a press, and whether this plugin is giving focus now.
  local given: focusContract.TargetHandle? = nil
  local giving = false
  -- Whether the mouse moved since the focus last followed it.
  local moved = false
  -- The kind of the target that took focus last, until its loss of the focus has been answered.
  local holding: ('native' | 'local')? = nil
  -- The panel whose frame the mouse moved onto or pressed. The keys are lunette's while the cursor stays on that frame, so
  -- a titlebar that something else moves under a still cursor takes no typing.
  local entered: Surface? = nil
  -- The panel whose frame leaves the keys alone, because another target took focus while the cursor was on it.
  local spared: Surface? = nil
  -- Whether the focused toolkit panel took focus by itself, as a menu does when it opens. It then keeps the keys on every
  -- frame, until the mouse moves onto another panel's content or presses something.
  local opened = false
  -- The panel that the cursor rested on when a window that opened took the keys. Motion within it takes nothing back, so
  -- the new window keeps the keys until the mouse goes somewhere else.
  local resting: Surface? = nil
  -- Whether the mouse has pressed something in this frame, so a target that takes focus now took it from the press.
  local pressing = false

  -- Answers whether the surface's content has keyboard focus afterwards.
  local function give(pointer: Pointer?, surface: Surface, native: ((lunette.Sink) -> boolean)?): boolean
    if surface.dead or surface.hidden or surface.locked or service:pointingSuppressed(surface) then
      return false
    end
    giving = true
    local taken = false
    protected.call('keyboard focus: give', function(): ()
      local sinkOf, followFocus = surface.sink, surface.followFocus
      local sink = if sinkOf then sinkOf(surface) else nil
      if sink then
        taken = if pointer then pointer:followFocus(sink) elseif native then native(sink) else false
      elseif followFocus then
        taken = followFocus(surface)
      end
    end)
    giving = false
    if taken then
      given = focus:focused()
    end
    return taken
  end

  local function onMirror(): boolean
    local under = service:under 'mouse'
    return under ~= nil
      and under.part == 'content'
      and not service:pointingSuppressed(under.surface)
      and mirrors(under.surface)
  end

  -- Whether the keys go to the host desktop because the mouse gave a mirror focus, by moving onto it or by a press.
  local function lent(): boolean
    local sink, pointer = focus:focusedSink(), service:pointerOf 'mouse'
    return sink ~= nil and sink.domain == 'host' and pointer ~= nil and focus:focused() == given
  end

  -- Ends the focus of a mirror that the cursor has left. The host desktop would otherwise keep every chord of lunette's.
  local function reclaim(): ()
    local target = given
    if target and not target.dead and lent() and not onMirror() then
      table.clear(trail)
      holding = nil
      target:blur()
    end
  end

  -- Returns the keys from a toolkit panel that closed, such as a menu, to the panel that had them before. A window that
  -- closes returns them to nothing, because the user would go on typing into another application.
  local function refill(pointer: Pointer, closed: 'native' | 'local'): ()
    while #trail > 0 do
      if closed == 'local' and give(pointer, trail[#trail]) then
        return
      elseif closed == 'native' or trail[#trail].sink then
        table.clear(trail)
      else
        table.remove(trail)
      end
    end
  end

  -- Moves focus to where the mouse went. A held key keeps the focus where it is until its release, so no stroke parts
  -- between two panels.
  local function settle(): ()
    local pointer = if follows then service:pointerOf 'mouse' else nil
    if not pointer then
      return
    end
    local closed = holding
    if closed and focus:focused() == nil then
      holding = nil
      refill(pointer, closed)
    end
    if not moved or pointer.session or frames:isTyping() then
      return
    end
    moved = false
    local under = service:under 'mouse'
    if resting then
      if under and under.surface == resting and focus:focused() ~= nil then
        return
      end
      resting = nil
    end
    if not under or under.part ~= 'content' or under.surface == trail[#trail] or not give(pointer, under.surface) then
      reclaim()
      return
    end
    for index = #trail, 1, -1 do
      if trail[index].dead or trail[index] == under.surface then
        table.remove(trail, index)
      end
    end
    table.insert(trail, under.surface)
  end

  local function frameUnder(): Surface?
    local under = service:under 'mouse'
    return if under and under.part == 'frame' then under.panel else nil
  end

  -- Takes the keys for lunette when the mouse has moved onto a frame.
  local function enter(): ()
    local panel = frameUnder()
    if panel ~= spared then
      spared = nil
    end
    entered = if spared == nil and not opened then panel else nil
  end

  service:onMotion(context, {
    run = function(pointer: Pointer, _under: interaction.Under?): ()
      if pointer.kind == 'mouse' then
        moved = true
        settle()
        enter()
      end
    end,
  })
  frames:onUpdate(context, {
    phase = 'input',
    run = function(_dt: number): ()
      pressing = false
    end,
  })
  frames:onUpdate(context, {
    phase = 'overlay',
    run = function(_dt: number): ()
      pressing = false
      settle()
    end,
  })
  frames:onBeforeKey(context, {
    run = function(): ()
      settle()
      -- A popup's keyboard grab in a client refuses the focus until the popup closes, so each key asks for it again.
      local target = given
      if target and not target.dead and focus:focused() == target then
        target:follow()
      end
    end,
  })

  focus:onChanged(context, {
    run = function(change: focusContract.Change): ()
      local kind = change.kind
      spared, opened = nil, false
      if change.target == nil or kind == 'none' then
        return
      end
      holding = kind
      if not giving then
        entered, spared, opened = nil, frameUnder(), kind == 'local' and not pressing
        if pressing then
          given = focus:focused()
        end
      end
    end,
  })

  workspaces.attach(context, service, {
    reset = function(preservingFocus: boolean): ()
      table.clear(trail)
      moved, resting = false, nil
      if not preservingFocus then
        given, holding, entered, spared, opened = nil, nil, nil, nil, false
      end
    end,
    give = function(mouse: Pointer?, surface: Surface, native: (lunette.Sink) -> boolean): boolean
      if not give(mouse, surface, native) then
        return false
      end
      table.insert(trail, surface)
      return true
    end,
  })

  if settings.opened then
    opening.attach(context, {
      busy = function(): boolean
        local pointer = service:pointerOf 'mouse'
        return frames:isTyping() or (pointer ~= nil and pointer.session ~= nil)
      end,
      kept = function(): boolean
        return opened and focus:focused() ~= nil
      end,
      give = function(surface: Surface, native: (lunette.Sink) -> boolean): boolean
        if not give(service:pointerOf 'mouse', surface, native) then
          return false
        end
        local under = service:under 'mouse'
        entered, spared, opened = nil, frameUnder(), false
        resting = if under and under.surface ~= surface then under.surface else nil
        moved = false
        table.insert(trail, surface)
        return true
      end,
    })
  end

  local bound = registrations.connect(
    context,
    'desktop/keyboard-focus/bindings',
    specs(function(): boolean
      return focus:focused() ~= nil
    end),
    {
      claims = {
        keys = function(): bindings.Claim?
          if entered and frameUnder() == entered then
            return 'lunette'
          end
          -- A mirror that a click focused keeps the typing under the click rule, and its chords end with its content.
          local sink = focus:focusedSink()
          return if sink and sink.domain == 'host' and (onMirror() or not lent()) then 'host' else nil
        end,
        mouse = function(): bindings.Claim?
          local pointer = service:pointerOf 'mouse'
          local under = if pointer and pointer.session == nil then service:under 'mouse' else nil
          return if under
              and under.part == 'content'
              and not service:pointingSuppressed(under.surface)
              and mirrors(under.surface)
            then 'host'
            else nil
        end,
      },
    }
  )

  local function pressed(): ()
    pressing, opened, spared, resting = true, false, nil, nil
    entered = frameUnder()
  end
  service:onEdge(context, {
    run = function(pointer: Pointer, _input: interaction.Input, edge: interaction.Edge): ()
      if pointer.kind == 'mouse' and (edge.primary or edge.secondary) then
        pressed()
      end
    end,
    miss = function(pointer: Pointer, _input: interaction.Input, missed: interaction.Miss): ()
      if pointer.kind == 'mouse' and (missed.primary or missed.secondary) then
        pressed()
      end
      -- With a modifier the click is a gesture of its own, which clears nothing.
      local modifiers = bound:modifiers()
      if
        pointer.kind == 'mouse'
        and missed.primary
        and (modifiers == nil or next(modifiers) == nil)
        and bound:applies('clear-focus', 'keyboardMouse')
      then
        table.clear(trail)
        holding = nil
        pointer:focus(nil)
        local target = given
        if target and not target.dead and focus:focused() == target then
          target:blur()
        end
      end
    end,
  })
end

return plugin.consumer<<Config, Settings>> {
  name = 'desktop/keyboard-focus',
  requires = { interaction.capability, focusContract.capability, frame.capability },
  schema = config.schema,
  init = init,
}
