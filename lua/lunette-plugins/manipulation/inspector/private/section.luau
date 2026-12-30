-- The Transform section that the inspector contributes to a panel's Settings popup. It shows the state of the panel
-- that the popup edits and edits it through one session at a time: an entry commits at once, a dial or slider drag
-- previews until its release commits it, and unmounting the section, which closing the popup does, reverts a preview
-- that has not committed. It places the Transform section's outlet, offers undo and redo while a history runs, and
-- shows the done action while the panel is selected.
local plugin = require '@lunette-plugin'
local interaction = require '@lunette-contracts/interaction'
local selectionContract = require '@lunette-contracts/selection'
local history = require '@lunette-contracts/history'
local transform = require '@lunette-contracts/transform'
local uiComponents = require '@lunette-contracts/ui-components'
local vocabulary = require '@lunette-contracts/vocabulary'
local ui = require '@lunette-plugins/ui/react'
local fields = require './fields'
local edit = require './edit'

local section = {}

type Field = fields.Field
type Target = interaction.Target
type TargetState = interaction.TargetState

-- What the section reads from its plugin. The selection and the history are nil while no provider runs.
export type Host = {
  read service: interaction.Service,
  read owner: plugin.Owner,
  -- Changes whenever something the section shows may have changed, so every mounted section renders again.
  read revision: ui.Store<number>,
  read selection: () -> selectionContract.Service?,
  read history: () -> history.Service?,
  -- Compares the target's state each frame while the returned function has not been called.
  read watch: (Target) -> () -> (),
}

-- The dials snap to whole multiples of this many degrees, and an entry gives any angle.
local ANGLE_SNAP = 5
-- The scale factor slider's range, about the width the panel had when the popup opened.
local FACTOR_LOW = 0.5
local FACTOR_HIGH = 2
-- How many times the density slider doubles or halves the density from its centre to either end.
local DOUBLINGS = 1

local LOCKED = 'The transform lock is on.'
local UNSUPPORTED: { [interaction.Component]: string } = {
  pose = 'This panel has no placement to edit.',
  scale = 'This panel cannot be scaled.',
  contentSize = "This panel's content size is fixed.",
  curvature = 'This panel cannot bend.',
}

-- The limits of the target's content size, which hold a density.
local function limitsOf(target: Target): vocabulary.ContentLimits?
  local surface = target.surface
  local limits = if surface then surface.contentLimits else nil
  return if surface and limits then limits(surface) else nil
end

local function reasonFor(target: Target, field: Field): string?
  if target.transformLocked then
    return LOCKED
  end
  local component = fields.component(field)
  return if target.supports[component] then nil else UNSUPPORTED[component]
end

-- The unit of a content size: a window's or a monitor's content counts logical pixels, and a toolkit panel's counts
-- layout units.
local function pixels(target: Target): boolean
  local surface = target.surface
  return surface ~= nil and (surface.kind == 'window' or surface.kind == 'monitor')
end

function section.component(host: Host): (props: uiComponents.SettingsSectionProps?) -> ui.Child
  return ui.component('TransformSection', function(props: uiComponents.SettingsSectionProps): ui.Child
    local c = ui.useComponents()
    ui.useStore(host.revision)
    local target = host.service:targetFor(props.surface)
    local edits = ui.useMemo(function(): edit.Edit?
      return if target then edit.new(host.service, host.owner, target) else nil
    end, { target })
    -- The scale factor is relative to the width the panel had when the section mounted, which is when the popup
    -- opened.
    local reference = ui.useMemo(function(): number?
      return if target then target:state().scale else nil
    end, { target })
    local texts, setTexts = ui.useState({} :: { [Field]: string })
    local invalid, setInvalid = ui.useState({} :: { [Field]: boolean })
    ui.useEffect(function(): (() -> ())?
      if target == nil then
        return nil
      end
      local stop = host.watch(target)
      return function(): ()
        stop()
        if edits then
          edits:revert()
        end
      end
    end, { target })
    if target == nil or edits == nil or target.dead then
      return nil
    end
    local current = target:state()

    local function setText(field: Field, text: string?): ()
      setTexts(function(previous: { [Field]: string }): { [Field]: string }
        local next = table.clone(previous)
        next[field] = text
        return next
      end)
    end

    local function setInvalidField(field: Field, value: boolean): ()
      setInvalid(function(previous: { [Field]: boolean }): { [Field]: boolean }
        if (previous[field] == true) == value then
          return previous
        end
        local next = table.clone(previous)
        next[field] = if value then true else nil
        return next
      end)
    end

    local function submit(field: Field, text: string): ()
      local value = fields.parse(text)
      local proposal = if value then fields.propose(target:state(), field, value, reference, limitsOf(target)) else nil
      if proposal == nil then
        setInvalidField(field, true)
        return
      end
      edits:commit(proposal)
      setText(field, nil)
      setInvalidField(field, false)
    end

    -- A dial or slider previews from the state its preview began at. A control that reports the value it started
    -- from, as a cancelled drag does, ends the preview.
    local function preview(field: Field, value: number): ()
      local start = edits:start()
      if start and value == fields.read(start, field, reference) then
        edits:revert()
        return
      end
      local proposal = fields.propose(start or target:state(), field, value, reference, limitsOf(target))
      if proposal then
        edits:preview(proposal)
      end
      setText(field, nil)
      setInvalidField(field, false)
    end

    local function release(field: Field, value: number): ()
      local proposal = fields.propose(edits:start() or target:state(), field, value, reference, limitsOf(target))
      if proposal then
        edits:commit(proposal)
      end
    end

    -- A dial or slider shows the value its preview started from, so a cancelled drag returns to it; its own preview
    -- shows the drag meanwhile.
    local function settled(field: Field): number
      return fields.read(edits:start() or current, field, reference) or 0
    end

    -- The density at a position of its slider, whose centre is the density that the drag started from.
    local function densityAt(position: number): number
      return settled 'density' * 2 ^ position
    end

    local function entry(field: Field, prefix: string, unit: string?): ui.Child
      local value = fields.read(current, field, reference)
      local reason = reasonFor(target, field)
      return c.TextField {
        key = field,
        value = texts[field] or (if value then fields.format(field, value) else ''),
        prefix = prefix,
        unit = unit,
        mono = true,
        grow = 1,
        -- Wide enough for a signed reading such as -12.345.
        minWidth = 0.07,
        invalid = invalid[field] == true,
        disabled = reason ~= nil,
        disabledReason = reason,
        onChange = function(text: string): ()
          setText(field, text)
          setInvalidField(field, false)
        end,
        onSubmit = function(text: string): ()
          submit(field, text)
        end,
        onCancel = function(_text: string): ()
          setText(field, nil)
          setInvalidField(field, false)
        end,
      }
    end

    local function dial(field: Field, label: string, limit: number): ui.Child
      local reason = reasonFor(target, field)
      return c.Angle {
        key = field,
        label = label,
        value = settled(field),
        min = 0,
        max = limit,
        snap = ANGLE_SNAP,
        showHeading = false,
        disabled = reason ~= nil,
        disabledReason = reason,
        onChange = function(value: number): ()
          preview(field, value)
        end,
        onCommit = function(value: number): ()
          release(field, value)
        end,
      }
    end

    local function group(key: string, label: string, ...: ui.Child): ui.Child
      return c.Column {
        key = key,
        gap = 'xs',
        c.Text { key = 'label', text = label, style = 'label', color = 'muted' },
        ...,
      }
    end

    local content = current.contentSize
    local unit = if pixels(target) then 'px' else nil
    local scaleReason = reasonFor(target, 'factor')
    local densityReason = reasonFor(target, 'density')
    local selection = host.selection()
    local selected = selection ~= nil and selection:selected(target)
    local historyService = host.history()

    local function historyButton(direction: 'undo' | 'redo'): ui.Child
      if historyService == nil then
        return nil
      end
      local view = historyService:view()
      local upcoming = view.entries[if direction == 'undo' then view.position else view.position + 1]
      local title = if direction == 'undo' then 'Undo' else 'Redo'
      return c.Button {
        key = direction,
        label = if upcoming then `{title} {upcoming.label}` else title,
        variant = 'quiet',
        disabledReason = if upcoming then nil elseif direction == 'undo' then 'Nothing to undo' else 'Nothing to redo',
        onActivate = function(): ()
          local service = host.history()
          if service then
            if direction == 'undo' then
              service:undo()
            else
              service:redo()
            end
          end
        end,
      }
    end

    return c.Body {
      key = 'transform',
      c.Text { key = 'title', text = 'Transform', style = 'heading' },
      group(
        'position',
        'Position',
        c.Row { key = 'fields', gap = 'xs', entry('x', 'X', 'm'), entry('y', 'Y', 'm'), entry('z', 'Z', 'm') }
      ),
      group(
        'orientation',
        'Orientation',
        c.Row {
          key = 'fields',
          gap = 'xs',
          entry('yaw', 'Yaw', '°'),
          entry('pitch', 'Pitch', '°'),
          entry('roll', 'Roll', '°'),
        },
        c.Row {
          key = 'dials',
          gap = 'xs',
          justify = 'space-around',
          dial('yaw', 'Yaw', 180),
          dial('pitch', 'Pitch', 90),
          dial('roll', 'Roll', 180),
        }
      ),
      group(
        'size',
        'Size',
        c.Row { key = 'fields', gap = 'xs', entry('width', 'Width', 'm'), entry('factor', 'Scale', '×') },
        c.Slider {
          key = 'factor-slider',
          label = 'Scale factor',
          value = settled 'factor',
          min = FACTOR_LOW,
          max = FACTOR_HIGH,
          detents = { { value = 1, label = '1×' } },
          showHeading = false,
          disabled = scaleReason ~= nil or reference == nil,
          disabledReason = scaleReason,
          onChange = function(value: number): ()
            preview('factor', value)
          end,
          onCommit = function(value: number): ()
            release('factor', value)
          end,
        }
      ),
      if content
        then group(
          'content',
          'Content',
          c.Row {
            key = 'fields',
            gap = 'xs',
            entry('contentWidth', 'W', unit),
            entry('contentHeight', 'H', unit),
          },
          c.Row {
            key = 'density',
            gap = 'xs',
            entry('density', 'Density', if unit then 'px/m' else '/m'),
          },
          c.Slider {
            key = 'density-slider',
            label = 'Change density',
            value = 0,
            min = -DOUBLINGS,
            max = DOUBLINGS,
            detents = { { value = 0, label = '1×' } },
            relative = true,
            showHeading = false,
            disabled = densityReason ~= nil,
            disabledReason = densityReason,
            onChange = function(position: number): ()
              preview('density', densityAt(position))
            end,
            onCommit = function(position: number): ()
              release('density', densityAt(position))
            end,
          }
        )
        else nil,
      c.Outlet { key = 'controls', outlet = transform.controls, props = {} },
      c.Row {
        key = 'actions',
        gap = 'xs',
        historyButton 'undo',
        historyButton 'redo',
        if selected
          then c.Button {
            key = 'done',
            label = 'Done',
            variant = 'primary',
            onActivate = function(): ()
              local service = host.selection()
              if service then
                service:clear()
              end
            end,
          }
          else nil,
      },
    }
  end)
end

return section
