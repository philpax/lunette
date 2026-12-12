-- Registers the wrist menu's own kinds: the lines of its clock, and a battery meter.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'

local kinds = {}

export type Constructors = {
  read Time: uiHost.Constructor,
  read Date: uiHost.Constructor,
  read Meter: uiHost.Constructor,
}

-- The date is a subtitle to the time: smaller than the theme's smallest text, with line heights that leave no room
-- between the two.
local DATE_SCALE = 0.72
local CLOCK_LINE_HEIGHT = 1.05

-- How far a meter's fill moves from the rail towards its colour. The percentage is drawn across both the fill and the
-- rail in one ink, so the fill stays close enough to the rail for the ink to read on it.
local FILL = 0.4

local function mix(from: uiHost.Color, to: uiHost.Color, amount: number): uiHost.Color
  return {
    from[1] + (to[1] - from[1]) * amount,
    from[2] + (to[2] - from[2]) * amount,
    from[3] + (to[3] - from[3]) * amount,
    1,
  }
end

local function line(
  host: uiHost.Service,
  owner: plugin.Owner,
  name: string,
  color: (uiHost.Colors) -> uiHost.Color,
  typography: (uiHost.Theme) -> (uiHost.Typography, number)
): uiHost.Constructor
  host:registerVisual(owner, name, function(node: uiHost.Node, draw: uiHost.Draw): ()
    draw:text { color = color(node.theme.colors) }
  end)
  return host:registerKind(owner, {
    name = name,
    role = 'text',
    layout = {
      kind = 'text',
      text = function(props: uiHost.Props): string
        return props.text
      end,
      textStyle = function(_props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutTextStyle
        local role, scale = typography(theme)
        return {
          family = role.family,
          size = role.size * scale,
          weight = role.weight,
          lineHeight = CLOCK_LINE_HEIGHT,
          align = 'center',
          wrap = 'none',
        }
      end,
    },
    visuals = { name },
  })
end

function kinds.register(host: uiHost.Service, owner: plugin.Owner): Constructors
  -- Clock line props: text.
  local time = line(host, owner, 'wrist-menu/time', function(colors: uiHost.Colors): uiHost.Color
    return colors.ink
  end, function(theme: uiHost.Theme): (uiHost.Typography, number)
    return theme.type.mono, 1
  end)
  local date = line(host, owner, 'wrist-menu/date', function(colors: uiHost.Colors): uiHost.Color
    return colors.muted
  end, function(theme: uiHost.Theme): (uiHost.Typography, number)
    return theme.type.caption, DATE_SCALE
  end)

  -- Meter props: level from 0 to 1, color (a colour role for the fill), width, height, and the text over it as
  -- children.
  host:registerVisual(owner, 'wrist-menu/meter', function(node: uiHost.Node, draw: uiHost.Draw): ()
    local theme = node.theme
    local colors = theme.colors
    local radius = theme.radii.control
    draw:box(nil, { fill = colors.rail, radius = radius, border = theme.sizes.rule, borderColor = colors.line })
    local level = math.clamp(node.props.level, 0, 1)
    if level > 0 then
      draw:box(
        { x = 0, y = 0, width = node.bounds.width * level, height = node.bounds.height },
        { fill = mix(colors.rail, (colors :: any)[node.props.color], FILL), radius = radius }
      )
    end
  end)
  local meter = host:registerKind(owner, {
    name = 'wrist-menu/meter',
    role = 'progressbar',
    semantics = function(props: uiHost.Props): uiHost.Semantics
      return { value = props.level, min = 0, max = 1 }
    end,
    layout = {
      kind = 'container',
      style = function(props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutStyle
        return {
          flexDirection = 'row',
          alignItems = 'center',
          justifyContent = 'center',
          minWidth = props.width,
          height = props.height,
          padding = { left = theme.spacing.xs, right = theme.spacing.xs },
        }
      end,
    },
    visuals = { 'wrist-menu/meter' },
  })
  return { Time = time, Date = date, Meter = meter }
end

return kinds
