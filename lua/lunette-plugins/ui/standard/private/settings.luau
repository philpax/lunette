-- The Settings control a titled panel shows in its header: quick lock icons, a gear, and a popup with the panel's
-- bend, axis, and both locks, beside the sections that other plugins contribute. The control reads one Controller, so
-- a native titlebar's Settings target the native panel and a toolkit panel's Settings target the panel that holds the
-- header. The bend and axis change through manipulation sessions on the panel's target, which the bending edits run.
-- Each control registers with the openers, so another plugin can open its popup.

local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local vocabulary = require '@lunette-contracts/vocabulary'
local schema = require '@lunette-plugin/schema'
local bending = require './bending'
local curvature = require './curvature'
local icons = require './icons'
local subject = require './subject'

local element = uiHost.element

local settings = {}

-- A sixteenth of a turn: the dials land on a readable bend or axis.
local ANGLE_SNAP = 22.5

-- One lock the control offers, and whether it applies to this panel. `reason` is shown when it does not.
export type Lock = {
  read available: boolean,
  read reason: string?,
  read get: () -> boolean,
  read set: (boolean) -> (),
}

export type Controller = {
  read bend: () -> uiHost.Bend,
  -- Whether the axis is offered, whether a bend away from the viewer is offered, and why the axis is not.
  read axis: boolean,
  read negative: boolean,
  read axisReason: string?,
  read inputLock: Lock,
  read transformLock: Lock,
}

local function checked(value: unknown): Controller
  local controller = value :: any
  if type(controller) ~= 'table' then
    error('ui standard: a properties controller is a table, not a ' .. type(controller))
  end
  if type(controller.bend) ~= 'function' then
    error 'ui standard: a properties controller has a bend function'
  end
  for _, name in { 'axis', 'negative' } do
    if type(controller[name]) ~= 'boolean' then
      error('ui standard: a properties controller has a boolean ' .. name)
    end
  end
  for _, name in { 'inputLock', 'transformLock' } do
    local lock = controller[name]
    if
      type(lock) ~= 'table'
      or type(lock.available) ~= 'boolean'
      or type(lock.get) ~= 'function'
      or type(lock.set) ~= 'function'
    then
      error('ui standard: a properties controller has a ' .. name .. ' with available, get, and set')
    end
  end
  return value :: Controller
end

settings.schema = schema.custom<<Controller>> { runtimeType = 'table', validate = checked }

-- One Settings control that stands for a surface. `open` answers false once the control's node is gone, `close` answers
-- whether the popup was open, and `live` answers false once its panel is destroyed.
type Opener = { read open: () -> boolean, read close: () -> boolean, read live: () -> boolean }

-- The Settings controls of the live panels, by the surface each stands for, which `openSettings` opens and
-- `closeSettings` closes.
export type Openers = {
  read register: (Openers, vocabulary.Surface, Opener) -> (),
  read open: (Openers, vocabulary.Surface) -> boolean,
  read close: (Openers, vocabulary.Surface) -> boolean,
}

-- A control registers at each expansion, so the newest expansion of the Panel that stands for a surface answers for it.
-- The entries of destroyed panels leave when a surface registers for the first time, which bounds the table by the
-- live panels.
function settings.openers(): Openers
  local bySurface: { [vocabulary.Surface]: Opener } = {}
  return {
    register = function(_self: Openers, surface: vocabulary.Surface, opener: Opener): ()
      if bySurface[surface] == nil then
        for listed, entry in bySurface do
          if not entry.live() then
            bySurface[listed] = nil
          end
        end
      end
      bySurface[surface] = opener
    end,
    open = function(_self: Openers, surface: vocabulary.Surface): boolean
      local entry = bySurface[surface]
      if entry == nil then
        return false
      end
      if entry.live() and entry.open() then
        return true
      end
      bySurface[surface] = nil
      return false
    end,
    close = function(_self: Openers, surface: vocabulary.Surface): boolean
      local entry = bySurface[surface]
      return entry ~= nil and entry.live() and entry.close()
    end,
  }
end

-- The default controller writes the panel the header is in, as a toolkit panel's Settings do.
local function ownPanel(act: uiHost.Actions): Controller
  return {
    bend = act.bend,
    axis = true,
    negative = true,
    axisReason = nil,
    inputLock = {
      available = true,
      reason = nil,
      get = act.locked,
      set = function(value: boolean): ()
        act.setLocked(value)
      end,
    },
    transformLock = {
      available = act.transformAvailable(),
      reason = if act.transformAvailable() then nil else 'This panel has no placement a grab can move.',
      get = act.transformLocked,
      set = function(value: boolean): ()
        act.setTransformLocked(value)
      end,
    },
  }
end

local function text(value: string, style: string, key: string, color: string?): uiHost.Element
  return element('lunette/text', { key = key, text = value, style = style, color = color })
end

-- Draws the header's lock icons and gear and, while open, the Settings popup.
function settings.control(
  props: uiHost.Props,
  state: { read [string]: any },
  act: uiHost.Actions,
  given: Controller?,
  openers: Openers?,
  bender: bending.Bending
): uiHost.Child
  if props.propertiesControl == false then
    return nil
  end
  local controller = given or ownPanel(act)
  local edited = subject.of(act.surface())
  local inputAvailable = controller.inputLock.available
  local transformAvailable = controller.transformLock.available

  -- A change made outside the control, such as the titlebar's own action, reaches the state on the next expand.
  local externalInput = controller.inputLock.get()
  local externalTransform = controller.transformLock.get()
  if
    not state.settingsOpen
    and (not state.seeded or state.inputLocked ~= externalInput or state.transformLocked ~= externalTransform)
  then
    act.setState { seeded = true, inputLocked = externalInput, transformLocked = externalTransform }
  end
  local inputLocked = if state.settingsOpen then state.inputLocked == true else externalInput
  local transformLocked = if state.settingsOpen then state.transformLocked == true else externalTransform

  local bend = controller.bend()
  local shown = curvature.read(bend)
  local bendLimit = curvature.MAX_BEND
  local minimum = if controller.negative then -bendLimit else 0
  local bendValue = math.clamp(shown.bend, minimum, bendLimit)
  local axisValue = shown.axis
  local axisRadians = math.rad(axisValue)
  local bendText = if type(state.bendText) == 'string' then state.bendText else curvature.format(bendValue)
  local axisText = if type(state.axisText) == 'string' then state.axisText else curvature.format(axisValue)

  -- Why the bend and axis cannot change now: the panel cannot bend, or the transform lock is on.
  local refusal = bender:refusal(edited)

  local function curveFor(degrees: number, axis: number): vocabulary.Curvature
    return { curve = curvature.curve(degrees, axis, bend.width, bend.height), axis = axis }
  end

  -- An edit that something other than the popup cancels has restored the panel, so the readings follow it again.
  local function restored(): ()
    act.setState { bendText = false, axisText = false, bendInvalid = false, axisInvalid = false }
  end

  local function preview(degrees: number, axis: number): ()
    if edited then
      bender:preview(edited, curveFor(degrees, axis), restored)
    end
  end

  -- A dial's release commits its drag as motion, and an entry commits its typed value as an exact state. A commit that
  -- could not begin, such as one on a target that another session holds, leaves the panel as it is, so the readings
  -- return to it.
  local function commit(degrees: number, axis: number, kind: 'motion' | 'exact'): ()
    if edited and bender:commit(edited, curveFor(degrees, axis), kind) then
      act.setState {
        bendText = curvature.format(degrees),
        axisText = curvature.format(curvature.wrapAxis(math.deg(axis))),
        bendInvalid = false,
        axisInvalid = false,
      }
    else
      restored()
    end
  end

  -- Opening reads the controller at that moment, and a popup that is already open keeps its uncommitted state.
  local function opening(current: { read [string]: any }): { [string]: any }
    if current.settingsOpen then
      return {}
    end
    local values = curvature.read(controller.bend())
    return {
      settingsOpen = true,
      seeded = true,
      inputLocked = controller.inputLock.get(),
      transformLocked = controller.transformLock.get(),
      bendText = curvature.format(math.clamp(values.bend, minimum, bendLimit)),
      axisText = curvature.format(values.axis),
      bendInvalid = false,
      axisInvalid = false,
    }
  end

  local function open(): ()
    act.setState(opening)
  end

  -- Closing cancels a live dial drag, which restores the curvature at its start.
  local function close(): ()
    act.setState { settingsOpen = false }
    bender:cancel(edited)
  end

  if openers and edited then
    openers:register(edited, {
      -- The host skips an update of a removed node without calling it, so a control whose node is gone answers false.
      open = function(): boolean
        local reached = false
        act.setState(function(current: { read [string]: any }): { [string]: any }
          reached = true
          return opening(current)
        end)
        return reached
      end,
      live = function(): boolean
        return act.surface() ~= nil
      end,
      close = function(): boolean
        if state.settingsOpen ~= true then
          return false
        end
        close()
        return true
      end,
    })
  end

  local function toggle(): ()
    if state.settingsOpen then
      close()
    else
      open()
    end
  end

  local function setInputLocked(value: boolean): ()
    act.setState { inputLocked = value }
    controller.inputLock.set(value)
  end

  local function setTransformLocked(value: boolean): ()
    act.setState { transformLocked = value }
    controller.transformLock.set(value)
  end

  -- A quick lock is an unlock affordance: it appears only while its lock is active, and the Settings toggles are the
  -- way to enable one. A hidden icon never offers to turn something on.
  local function lockButton(
    key: string,
    icon: uiHost.ImageSource,
    value: boolean,
    label: string,
    run: () -> ()
  ): uiHost.Element?
    local available = if key == 'input-lock' then inputAvailable else transformAvailable
    if not available or not value then
      return nil
    end
    return element('lunette/button', {
      key = key,
      label = label,
      icon = icon,
      active = true,
      variant = 'band',
      onActivate = run,
    })
  end

  local function column(
    key: string,
    label: string,
    value: number,
    valueText: string,
    invalid: boolean,
    disabled: boolean,
    reason: string?,
    low: number,
    high: number,
    negatable: boolean,
    applyPreview: (number) -> (),
    applyCommit: (number) -> (),
    onText: (string) -> (),
    onTextCommit: (string) -> ()
  ): uiHost.Element
    return element('lunette/column', {
      key = key,
      gap = 'xs',
      element('lunette/row', {
        key = 'heading',
        align = 'center',
        gap = 'sm',
        element('lunette/text', { key = 'label', text = label, style = 'body', grow = 1 }),
        element('lunette/text-field', {
          key = 'value',
          value = valueText,
          mono = true,
          grow = 0,
          -- Wide enough for a signed three-digit reading, such as -180.0.
          minWidth = 0.07,
          invalid = invalid,
          disabled = disabled,
          disabledReason = reason,
          onChange = onText,
          onSubmit = onTextCommit,
          onCancel = function()
            act.setState { bendText = curvature.format(bendValue), axisText = curvature.format(axisValue) }
          end,
        }),
      }),
      -- The dial draws no heading of its own: the row above holds the label and the numeric entry.
      element('lunette/angle', {
        label = label,
        value = value,
        min = low,
        max = high,
        snap = ANGLE_SNAP,
        negatable = negatable,
        showHeading = false,
        disabled = disabled,
        disabledReason = reason,
        onChange = applyPreview,
        onCommit = applyCommit,
        -- A cancelled drag ends its session, which restores the curvature at its start and frees the panel.
        onCancel = function()
          bender:cancel(edited)
          restored()
        end,
      }),
    })
  end

  local function bendEntry(text: string): ()
    act.setState { bendText = text, bendInvalid = false }
  end

  local function bendSubmit(text: string): ()
    local value = tonumber(text)
    if not value or value ~= value or value == math.huge or value == -math.huge then
      act.setState { bendInvalid = true }
      return
    end
    local clamped = math.clamp(value, minimum, bendLimit)
    commit(clamped, axisRadians, 'exact')
  end

  local function axisEntry(text: string): ()
    act.setState { axisText = text, axisInvalid = false }
  end

  local function axisSubmit(text: string): ()
    local value = curvature.parse(text, -curvature.MAX_AXIS, curvature.MAX_AXIS)
    if not value then
      act.setState { axisInvalid = true }
      return
    end
    local axis = math.rad(curvature.wrapAxis(value))
    commit(bendValue, axis, 'exact')
  end

  local popup = if state.settingsOpen
    then element('lunette/portal', {
      key = 'popup',
      placement = 'below',
      handoff = true,
      -- The popup is parented to the panel, so a bend does not turn or move the control being used.
      sticky = true,
      onDismiss = close,
      element('lunette/menu', {
        -- The contributed sections sit beside the panel's own controls and bring their own padding, so an outlet
        -- without contributions adds no space.
        element('lunette/row', {
          align = 'start',
          gap = 0,
          element('lunette/body', {
            key = 'body',
            gap = 'md',
            text('Settings', 'heading', 'title'),
            column(
              'bend',
              'Bend',
              bendValue,
              bendText,
              state.bendInvalid == true,
              refusal ~= nil,
              refusal,
              0,
              bendLimit,
              controller.negative,
              function(value: number)
                act.setState { bendText = curvature.format(value), bendInvalid = false }
                preview(value, axisRadians)
              end,
              function(value: number)
                commit(value, axisRadians, 'motion')
              end,
              bendEntry,
              bendSubmit
            ),
            column(
              'axis',
              'Axis',
              axisValue,
              axisText,
              state.axisInvalid == true,
              refusal ~= nil or not controller.axis,
              refusal or controller.axisReason,
              0,
              curvature.MAX_AXIS,
              controller.axis,
              function(value: number)
                act.setState { axisText = curvature.format(value), axisInvalid = false }
                preview(bendValue, math.rad(value))
              end,
              function(value: number)
                commit(bendValue, math.rad(curvature.wrapAxis(value)), 'motion')
              end,
              axisEntry,
              axisSubmit
            ),
            -- A disabled control states its reason in place, not only in the hover tooltip.
            if refusal
              then text(refusal, 'caption', 'curvature-reason', 'muted')
              elseif not controller.axis then text(
                controller.axisReason or 'The axis is unavailable.',
                'caption',
                'axis-reason',
                'muted'
              )
              else nil,
            element('lunette/separator', {}),
            element('lunette/toggle', {
              key = 'input-lock',
              label = 'Input lock',
              value = inputLocked,
              disabled = not inputAvailable,
              disabledReason = controller.inputLock.reason,
              onChange = setInputLocked,
            }),
            element('lunette/toggle', {
              key = 'transform-lock',
              label = 'Transform lock',
              value = transformLocked,
              disabled = not transformAvailable,
              disabledReason = controller.transformLock.reason,
              onChange = setTransformLocked,
            }),
          }),
          if edited
            then element('lunette/outlet', {
              key = 'sections',
              outlet = uiComponents.settingsSections,
              props = { surface = edited },
            })
            else nil,
        }),
      }),
    })
    else nil

  return element('lunette/row', {
    key = 'settings',
    align = 'center',
    gap = 'xs',
    lockButton('input-lock', icons.inputLock, inputLocked, 'Unlock input', function()
      setInputLocked(not inputLocked)
    end),
    lockButton('transform-lock', icons.transformLock, transformLocked, 'Unlock transform', function()
      setTransformLocked(not transformLocked)
    end),
    element('lunette/button', {
      key = 'gear',
      label = 'Settings',
      icon = icons.gear,
      active = state.settingsOpen == true,
      variant = 'band',
      onActivate = toggle,
    }),
    popup,
  })
end

return settings
