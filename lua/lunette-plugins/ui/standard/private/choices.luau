-- Choice kinds: toggles, checkboxes, radio groups, segmented controls, and dropdowns.

local lunette = require '@lunette'
local uiHost = require '@lunette-contracts/ui-host'
local schema = require '@lunette-plugin/schema'
local tokens = require './tokens'
local shapes = require './props'

local optional = schema.optional

local choices = {}

local element = uiHost.element

local function activateOnly(node: uiHost.Node, event: uiHost.Event, base: (uiHost.Node, uiHost.Event) -> ()): ()
  if event.kind == 'activate' then
    if tokens.enabled(node.props) then
      node:emit 'onActivate'
    end
  elseif
    event.kind ~= 'press'
    and event.kind ~= 'release'
    and event.kind ~= 'hover-enter'
    and event.kind ~= 'hover-leave'
  then
    base(node, event)
  end
end

-- A check mark as two bars, in the box's coordinates, as a fraction of its size.
function choices.checkMark(
  draw: uiHost.Draw,
  x: number,
  y: number,
  size: number,
  color: uiHost.Color,
  offset: number
): ()
  local stroke = size * 0.14
  local function bar(x1: number, y1: number, x2: number, y2: number): ()
    local ax, ay, bx, by = x + x1 * size, y + y1 * size, x + x2 * size, y + y2 * size
    local length = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2) + stroke
    draw:box({ x = (ax + bx) / 2 - length / 2, y = (ay + by) / 2 - stroke / 2, width = length, height = stroke }, {
      fill = color,
      radius = stroke / 2,
      rotation = math.atan2(by - ay, bx - ax),
      offset = offset,
    })
  end
  bar(0.24, 0.52, 0.42, 0.7)
  bar(0.42, 0.7, 0.76, 0.32)
end

-- A downward chevron, centred in the box.
function choices.chevron(draw: uiHost.Draw, bounds: uiHost.Rect, color: uiHost.Color, open: boolean): ()
  local size = math.min(bounds.width, bounds.height)
  local stroke = size * 0.14
  local cx, cy = bounds.x + bounds.width / 2, bounds.y + bounds.height / 2
  local reach = size * 0.22
  -- Closed, the chevron points down: its arms rise from the centre to the ends. Open, it points up.
  local lift = if open then -reach * 0.5 else reach * 0.5
  for _, side in { -1, 1 } do
    local length = math.sqrt(2) * reach + stroke
    local angle = if open then side * math.pi / 4 else -side * math.pi / 4
    draw:box({ x = cx + side * reach / 2 - length / 2, y = cy - lift - stroke / 2, width = length, height = stroke }, {
      fill = color,
      radius = stroke / 2,
      rotation = angle,
    })
  end
end

function choices.register(service: uiHost.Service, owner: any): { [string]: uiHost.Constructor }
  local constructors: { [string]: uiHost.Constructor } = {}

  -- A row that the whole of activates, with a quiet hover fill. A keyed row is a raised key of its own, as each option
  -- of a single choice is, and stands taller while selected.
  service:registerKind(owner, {
    name = 'lunette/choice-row',
    props = shapes.disableable {
      onActivate = optional(shapes.activate),
      keyed = optional(schema.boolean()),
      selected = optional(schema.boolean()),
    },
    focus = 'pointer',
    layout = {
      kind = 'container',
      style = function(props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutStyle
        local inset = if props.keyed then theme.spacing.md else theme.spacing.sm
        return {
          flexDirection = 'row',
          alignItems = 'center',
          gap = theme.spacing.md,
          minHeight = if props.keyed then theme.sizes.control else theme.sizes.row,
          padding = { left = inset, right = inset },
          margin = if props.keyed then nil else { left = -inset, right = -inset },
        }
      end,
    },
    elevation = function(props: uiHost.Props, theme: uiHost.Theme): number
      if not props.keyed then
        return 0
      end
      return if props.selected then theme.elevation.selected else theme.elevation.raised * 0.8
    end,
    response = { lift = true, travel = true },
    interactive = function(props: uiHost.Props): boolean
      return tokens.enabled(props)
    end,
    visuals = { 'lunette/choice-row' },
    event = activateOnly,
  })
  service:registerVisual(owner, 'lunette/choice-row', function(node: uiHost.Node, draw: uiHost.Draw)
    local theme = node.theme
    if node.props.keyed then
      draw:box(nil, {
        fill = if node.state.hovered then theme.colors.hover else theme.colors.raised,
        radius = theme.radii.control,
        side = theme.colors.side,
        edges = true,
      })
    elseif node.state.hovered then
      draw:box(nil, { fill = theme.colors.hover, radius = theme.radii.control })
    end
  end)

  service:registerKind(owner, {
    name = 'lunette/switch',
    props = shapes.disableable {
      value = optional(schema.boolean()),
    },
    layout = {
      kind = 'container',
      style = function(_props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutStyle
        return { width = theme.sizes.toggleWidth, height = theme.sizes.toggleHeight, shrink = 0 }
      end,
    },
    visuals = { 'lunette/switch' },
  })
  service:registerVisual(owner, 'lunette/switch', function(node: uiHost.Node, draw: uiHost.Draw)
    local theme = node.theme
    local bounds = node.bounds
    local on = node.props.value == true
    local enabled = tokens.enabled(node.props)
    draw:box(nil, {
      fill = if on and enabled then theme.colors.accent else theme.colors.rail,
      radius = theme.radii.control,
      edges = true,
    })
    -- The thumb stands proud of the track, as a key does: muted while off, in the accent's ink while on.
    local inset = theme.spacing.xs * 0.75
    local size = bounds.height - inset * 2
    local x = if on then bounds.width - inset - size else inset
    local thumb = if not enabled then theme.colors.sunken elseif on then theme.colors.accentInk else theme.colors.muted
    draw:box({ x = x, y = inset, width = size, height = size }, {
      fill = thumb,
      radius = theme.radii.control,
      side = theme.colors.side,
      offset = theme.elevation.raised,
      edges = true,
    })
  end)

  local function label(props: uiHost.Props, key: string): uiHost.Element
    return element('lunette/column', {
      key = key,
      grow = 1,
      shrink = 1,
      element('lunette/text', {
        key = 'label',
        text = props.label or '',
        style = 'body',
        color = if tokens.enabled(props) then 'ink' else 'muted',
      }),
      if props.detail
        then element('lunette/text', { key = 'detail', text = props.detail, style = 'caption', color = 'muted' })
        else nil,
      if props.disabledReason
        then element(
          'lunette/text',
          { key = 'reason', text = props.disabledReason, style = 'caption', color = 'muted' }
        )
        else nil,
    })
  end

  -- Toggle props: label, detail, value, onChange, and disabledReason.
  constructors.Toggle = service:registerKind(owner, {
    name = 'lunette/toggle',
    props = shapes.disableable {
      label = optional(schema.string()),
      detail = optional(schema.string()),
      value = optional(schema.boolean()),
      onChange = optional(schema.callback(function(_value: boolean) end)),
    },
    role = 'switch',
    semantics = function(props: uiHost.Props, state: { read [string]: any }): uiHost.Semantics
      return { name = props.label, checked = props.value == true, disabled = not tokens.enabled(props) }
    end,
    expand = function(
      props: uiHost.Props,
      _children: { read [number]: uiHost.Element },
      _state: { read [string]: any },
      act: uiHost.Actions
    ): uiHost.Child
      local disabled = not tokens.enabled(props)
      return {
        element('lunette/choice-row', {
          key = 'row',
          disabled = disabled,
          disabledReason = props.disabledReason,
          onActivate = function()
            act.emit('onChange', not props.value)
          end,
          label(props, 'text'),
          element('lunette/switch', {
            key = 'switch',
            value = props.value,
            disabled = disabled,
            disabledReason = props.disabledReason,
          }),
        }),
      }
    end,
  })

  service:registerKind(owner, {
    name = 'lunette/check',
    props = schema.object {
      value = optional(schema.boolean()),
      shape = optional(schema.enum { 'round', 'square' }),
    },
    layout = {
      kind = 'container',
      style = function(_props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutStyle
        return { width = theme.sizes.check, height = theme.sizes.check, shrink = 0 }
      end,
    },
    visuals = { 'lunette/check' },
  })
  service:registerVisual(owner, 'lunette/check', function(node: uiHost.Node, draw: uiHost.Draw)
    local theme = node.theme
    local bounds = node.bounds
    local on = node.props.value == true
    local round = node.props.shape == 'round'
    local selectedLift = if on and round then theme.elevation.selected else theme.elevation.raised * 0.6
    local radius = if round then bounds.width / 2 else theme.radii.control
    if round and not on then
      -- An unchosen option's disc is an open ring.
      draw:box(nil, {
        fill = theme.colors.raised,
        border = theme.sizes.rule * 2.5,
        borderColor = theme.colors.line,
        radius = radius,
        offset = theme.elevation.contentOffset,
      })
      return
    end
    draw:box(nil, {
      fill = if on then theme.colors.accent else theme.colors.raised,
      radius = radius,
      side = theme.colors.side,
      offset = selectedLift,
      edges = true,
    })
    if on and round then
      local dot = bounds.width * 0.36
      draw:box({ x = (bounds.width - dot) / 2, y = (bounds.height - dot) / 2, width = dot, height = dot }, {
        fill = theme.colors.accentInk,
        radius = dot / 2,
        offset = selectedLift,
      })
    elseif on then
      choices.checkMark(draw, 0, 0, bounds.width, theme.colors.accentInk, selectedLift)
    end
  end)

  -- Checkbox props: label, detail, value, onChange, and disabledReason.
  constructors.Checkbox = service:registerKind(owner, {
    name = 'lunette/checkbox',
    props = shapes.disableable {
      label = optional(schema.string()),
      detail = optional(schema.string()),
      value = optional(schema.boolean()),
      onChange = optional(schema.callback(function(_value: boolean) end)),
    },
    role = 'checkbox',
    semantics = function(props: uiHost.Props, state: { read [string]: any }): uiHost.Semantics
      return { name = props.label, checked = props.value == true, disabled = not tokens.enabled(props) }
    end,
    expand = function(
      props: uiHost.Props,
      _children: { read [number]: uiHost.Element },
      _state: { read [string]: any },
      act: uiHost.Actions
    ): uiHost.Child
      return {
        element('lunette/choice-row', {
          key = 'row',
          disabled = not tokens.enabled(props),
          disabledReason = props.disabledReason,
          onActivate = function()
            act.emit('onChange', not props.value)
          end,
          element('lunette/check', { key = 'box', value = props.value }),
          label(props, 'text'),
        }),
      }
    end,
  })

  -- RadioGroup props: options, value, and onChange, which receives the chosen option's id.
  constructors.RadioGroup = service:registerKind(owner, {
    name = 'lunette/radio-group',
    props = schema.object {
      options = optional(schema.array(shapes.option)),
      value = optional(schema.string()),
      onChange = optional(schema.callback(function(_value: string) end)),
    },
    role = 'radiogroup',
    semantics = function(props: uiHost.Props, state: { read [string]: any }): uiHost.Semantics
      return { value = props.value }
    end,
    layout = {
      kind = 'container',
      style = function(_props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutStyle
        return { flexDirection = 'column', alignItems = 'stretch', gap = theme.spacing.sm }
      end,
    },
    expand = function(
      props: uiHost.Props,
      _children: { read [number]: uiHost.Element },
      _state: { read [string]: any },
      act: uiHost.Actions
    ): uiHost.Child
      local rows = {}
      for _, option in props.options or {} do
        rows[#rows + 1] = element('lunette/choice-row', {
          key = uiHost.keyOf(option.id),
          keyed = true,
          selected = option.id == props.value,
          disabledReason = option.disabledReason,
          onActivate = function()
            act.emit('onChange', option.id)
          end,
          element('lunette/check', { key = 'disc', value = option.id == props.value, shape = 'round' }),
          label(option, 'text'),
        })
      end
      return rows
    end,
  })

  service:registerKind(owner, {
    name = 'lunette/segment',
    props = shapes.disableable {
      selected = optional(schema.boolean()),
      onActivate = optional(shapes.activate),
      -- A tab stands up from its strip as a key even while unselected, where a segment lies in its track.
      tab = optional(schema.boolean()),
    },
    role = 'tab',
    semantics = function(props: uiHost.Props, state: { read [string]: any }): uiHost.Semantics
      return { selected = props.selected == true }
    end,
    focus = 'pointer',
    layout = {
      kind = 'container',
      style = function(_props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutStyle
        return {
          flexDirection = 'row',
          alignItems = 'center',
          justifyContent = 'center',
          grow = 1,
          minHeight = theme.sizes.control - theme.spacing.xs,
          padding = { left = theme.spacing.md, right = theme.spacing.md },
        }
      end,
    },
    elevation = function(props: uiHost.Props, theme: uiHost.Theme): number
      if props.tab then
        return if props.selected then theme.elevation.selected else theme.elevation.raised * 0.5
      end
      return if props.selected then theme.elevation.raised else 0
    end,
    response = { lift = true, travel = true },
    interactive = function(props: uiHost.Props): boolean
      return tokens.enabled(props)
    end,
    visuals = { 'lunette/segment' },
    event = activateOnly,
  })
  -- A selected segment or tab is a raised face with a square accent underline. An unselected tab is a lower key whose
  -- face lies between the raised and surface colours.
  service:registerVisual(owner, 'lunette/segment', function(node: uiHost.Node, draw: uiHost.Draw)
    local theme = node.theme
    local bounds = node.bounds
    if node.props.tab and not node.props.selected then
      local raised, surface = theme.colors.raised, theme.colors.surface
      local face = {
        surface[1] + (raised[1] - surface[1]) * 0.55,
        surface[2] + (raised[2] - surface[2]) * 0.55,
        surface[3] + (raised[3] - surface[3]) * 0.55,
        1,
      }
      draw:box(nil, {
        fill = if node.state.hovered then theme.colors.hover else face,
        radius = theme.radii.control,
        side = theme.colors.side,
        edges = true,
      })
    elseif node.props.selected then
      draw:box(nil, {
        fill = if node.state.hovered then theme.colors.hover else theme.colors.raised,
        radius = theme.radii.control,
        side = theme.colors.side,
        edges = true,
      })
      local line = theme.sizes.underline * 2
      draw:box({ x = 0, y = bounds.height - line, width = bounds.width, height = line }, { fill = theme.colors.accent })
    elseif node.state.hovered then
      draw:box(nil, { fill = theme.colors.hover, radius = theme.radii.control })
    end
  end)

  service:registerKind(owner, {
    name = 'lunette/segment-track',
    props = schema.object {
      alignSelf = optional(shapes.align),
    },
    layout = {
      kind = 'container',
      style = function(props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutStyle
        return {
          flexDirection = 'row',
          gap = theme.spacing.xs,
          padding = theme.spacing.xs * 0.75,
          alignSelf = props.alignSelf or 'stretch',
        }
      end,
    },
    visuals = { 'lunette/segment-track' },
  })
  service:registerVisual(owner, 'lunette/segment-track', function(node: uiHost.Node, draw: uiHost.Draw)
    draw:box(nil, { fill = node.theme.colors.sunken, radius = node.theme.radii.control })
  end)

  -- Segmented props: options, value, and onChange.
  constructors.Segmented = service:registerKind(owner, {
    name = 'lunette/segmented',
    props = schema.object {
      options = optional(schema.array(shapes.option)),
      value = optional(schema.string()),
      onChange = optional(schema.callback(function(_value: string) end)),
      alignSelf = optional(shapes.align),
      label = optional(schema.string()),
    },
    role = 'radiogroup',
    semantics = function(props: uiHost.Props, state: { read [string]: any }): uiHost.Semantics
      return { value = props.value }
    end,
    expand = function(
      props: uiHost.Props,
      _children: { read [number]: uiHost.Element },
      _state: { read [string]: any },
      act: uiHost.Actions
    ): uiHost.Child
      local segments = {}
      for _, option in props.options or {} do
        local selected = option.id == props.value
        segments[#segments + 1] = element('lunette/segment', {
          key = uiHost.keyOf(option.id),
          selected = selected,
          disabledReason = option.disabledReason,
          onActivate = function()
            act.emit('onChange', option.id)
          end,
          element('lunette/text', {
            key = 'label',
            text = option.label,
            style = 'label',
            color = if selected then 'ink' else 'muted',
            wrap = false,
          }),
        })
      end
      local track = element('lunette/segment-track', { key = 'track', alignSelf = props.alignSelf, segments })
      if props.label == nil then
        return track
      end
      return element('lunette/column', {
        key = 'labelled',
        gap = 'xs',
        element('lunette/text', { key = 'label', text = props.label, style = 'caption', color = 'muted' }),
        track,
      })
    end,
  })

  constructors.Dropdown = choices.registerDropdown(service, owner)
  return constructors
end

function choices.registerDropdown(service: uiHost.Service, owner: any): uiHost.Constructor
  service:registerKind(owner, {
    name = 'lunette/chevron',
    props = schema.object {
      open = optional(schema.boolean()),
      band = optional(schema.boolean()),
    },
    layout = {
      kind = 'container',
      style = function(_props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutStyle
        return { width = theme.spacing.lg, height = theme.spacing.lg, shrink = 0 }
      end,
    },
    visuals = { 'lunette/chevron' },
  })
  service:registerVisual(owner, 'lunette/chevron', function(node: uiHost.Node, draw: uiHost.Draw)
    local colors = node.theme.colors
    choices.chevron(
      draw,
      node.bounds,
      if node.props.band then colors.bandInk else colors.muted,
      node.props.open == true
    )
  end)

  service:registerKind(owner, {
    name = 'lunette/menu',
    motion = { enter = 'fade', exit = 'fade' },
    props = schema.object {},
    layout = {
      kind = 'container',
      style = function(_props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutStyle
        return {
          flexDirection = 'column',
          alignItems = 'stretch',
          padding = theme.spacing.xs,
          gap = theme.spacing.xs * 0.5,
        }
      end,
    },
    elevation = 'popover',
    visuals = { 'lunette/menu' },
  })
  service:registerVisual(owner, 'lunette/menu', function(node: uiHost.Node, draw: uiHost.Draw)
    local theme = node.theme
    draw:box(nil, { fill = theme.colors.raised, radius = theme.radii.control, side = theme.colors.side, edges = true })
  end)

  service:registerKind(owner, {
    name = 'lunette/menu-item',
    props = shapes.disableable {
      current = optional(schema.boolean()),
      onActivate = optional(shapes.activate),
    },
    role = 'menuitem',
    semantics = function(props: uiHost.Props, state: { read [string]: any }): uiHost.Semantics
      return { checked = props.current == true }
    end,
    focus = 'pointer',
    layout = {
      kind = 'container',
      style = function(_props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutStyle
        return {
          flexDirection = 'row',
          alignItems = 'center',
          gap = theme.spacing.sm,
          minHeight = theme.sizes.control,
          padding = { left = theme.spacing.sm, right = theme.spacing.sm },
        }
      end,
    },
    interactive = function(props: uiHost.Props): boolean
      return tokens.enabled(props)
    end,
    visuals = { 'lunette/menu-item' },
    event = activateOnly,
  })
  service:registerVisual(owner, 'lunette/menu-item', function(node: uiHost.Node, draw: uiHost.Draw)
    local theme = node.theme
    if node.state.hovered then
      draw:box(nil, { fill = theme.colors.hover, radius = theme.radii.control })
    end
    -- The current item carries a check.
    if node.props.current then
      local size = theme.spacing.lg
      choices.checkMark(draw, theme.spacing.sm * 0.5, (node.bounds.height - size) / 2, size, theme.colors.accent, 0)
    end
  end)

  -- Dropdown props: options, value, onChange, placeholder, and variant. The menu opens below the trigger. The `band`
  -- variant draws the trigger as a header band's button does.
  return service:registerKind(owner, {
    name = 'lunette/dropdown',
    props = schema.object {
      options = optional(schema.array(shapes.option)),
      value = optional(schema.string()),
      onChange = optional(schema.callback(function(_value: string) end)),
      placeholder = optional(schema.string()),
      variant = optional(schema.enum { 'default', 'band' }),
      alignSelf = optional(shapes.align),
      grow = optional(schema.number()),
    },
    role = 'combobox',
    semantics = function(props: uiHost.Props, state: { read [string]: any }): uiHost.Semantics
      return { value = props.value, expanded = state.open == true }
    end,
    layout = {
      kind = 'container',
      style = function(props: uiHost.Props): lunette.LayoutStyle
        return {
          flexDirection = 'column',
          alignItems = 'stretch',
          alignSelf = props.alignSelf,
          grow = props.grow,
        }
      end,
    },
    -- A ray press opens the menu at once, so the press can drag onto an item and release there; `pressOpened` keeps
    -- that press's own activation from closing the menu again.
    state = { open = false, pressOpened = false },
    expand = function(
      props: uiHost.Props,
      _children: { read [number]: uiHost.Element },
      state: { read [string]: any },
      act: uiHost.Actions
    ): uiHost.Child
      local selected = nil
      for _, option in props.options or {} do
        if option.id == props.value then
          selected = option
        end
      end
      local band = props.variant == 'band'
      local items = {}
      if state.open then
        for _, option in props.options or {} do
          items[#items + 1] = element('lunette/menu-item', {
            key = uiHost.keyOf(option.id),
            current = option.id == props.value,
            disabledReason = option.disabledReason,
            onActivate = function()
              act.setState { open = false, pressOpened = false }
              act.emit('onChange', option.id)
            end,
            element('lunette/spacer', { key = 'mark', grow = 0, width = 0.012 }),
            element('lunette/text', { key = 'label', text = option.label, style = 'body', wrap = false }),
          })
        end
      end
      return {
        element('lunette/button-face', {
          key = 'trigger',
          variant = if band then 'band' else 'default',
          onPress = function(source: string)
            if source ~= 'ray' then
              return
            end
            act.setState(function(current: { read [string]: any }): { [string]: any }
              return if current.open then { pressOpened = false } else { open = true, pressOpened = true }
            end)
          end,
          onActivate = function()
            act.setState(function(current: { read [string]: any }): { [string]: any }
              if current.pressOpened then
                return { pressOpened = false }
              end
              return { open = not current.open }
            end)
          end,
          element('lunette/text', {
            key = 'value',
            text = if selected then selected.label else props.placeholder or '',
            style = 'body',
            color = if band then 'bandInk' elseif selected then 'ink' else 'muted',
            grow = 1,
            wrap = false,
          }),
          element('lunette/chevron', { key = 'chevron', open = state.open, band = band }),
        }),
        -- The menu is an overlay: it extends past the dropdown's panel and closes on a press outside it.
        if state.open
          then element('lunette/portal', {
            key = 'menu',
            matchWidth = true,
            handoff = true,
            onDismiss = function()
              act.setState { open = false, pressOpened = false }
            end,
            element('lunette/menu', { items }),
          })
          else nil,
      }
    end,
  })
end

return choices
