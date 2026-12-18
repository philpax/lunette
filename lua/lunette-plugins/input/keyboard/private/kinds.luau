-- Registers the keyboard's kinds: the area that holds the keys, a key, and its legend.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'

local kinds = {}

export type Constructors = {
  read Keys: uiHost.Constructor,
  read Key: uiHost.Constructor,
  read Legend: uiHost.Constructor,
}

-- The share of a key's face its legend may span, and the width of a letter as a share of its size, which is an
-- estimate on the wide side for the interface face. Together they keep a word, or enlarged text, on its key.
local LEGEND_SPAN = 0.86
local LETTER_WIDTH = 0.6
-- The label role's size before the text scale, which the theme's label role divides to give the scale.
local LABEL_SIZE = 0.012

function kinds.register(host: uiHost.Service, owner: plugin.Owner): Constructors
  -- Keys props: width and height in metres. Its children place themselves.
  local area = host:registerKind(owner, {
    name = 'keyboard/keys',
    role = 'group',
    layout = {
      kind = 'container',
      style = function(props: uiHost.Props): lunette.LayoutStyle
        return { position = 'relative', width = props.width, height = props.height, shrink = 0 }
      end,
    },
  })

  -- Key props: code, action, and legend, which describe the key; held, for an active modifier or layer; x, y, width,
  -- and height in metres from the area's corner; gap, the space between faces; and onPress and onRelease. A key's
  -- box reaches halfway across the gaps around it, so a press between two faces still lands on a key.
  host:registerVisual(owner, 'keyboard/key', function(node: uiHost.Node, draw: uiHost.Draw): ()
    local theme = node.theme
    local colors = theme.colors
    local gap, bounds = node.props.gap, node.bounds
    draw:box({ x = gap / 2, y = gap / 2, width = bounds.width - gap, height = bounds.height - gap }, {
      fill = if node.props.held
        then colors.accent
        elseif node.state.pressed then colors.pressed
        elseif node.state.hovered then colors.hover
        else colors.raised,
      radius = theme.radii.control,
      side = colors.side,
      edges = true,
    })
  end)
  local key = host:registerKind(owner, {
    name = 'keyboard/key',
    role = 'button',
    semantics = function(props: uiHost.Props): uiHost.Semantics
      return { name = props.legend, selected = props.held == true }
    end,
    layout = {
      kind = 'container',
      style = function(props: uiHost.Props): lunette.LayoutStyle
        return {
          position = 'absolute',
          left = props.x,
          top = props.y,
          width = props.width,
          height = props.height,
          alignItems = 'center',
          justifyContent = 'center',
        }
      end,
    },
    elevation = 'raised',
    response = { lift = true, travel = true },
    -- The focused field keeps the focus, so the key types into it.
    focus = 'none',
    visuals = { 'keyboard/key' },
    event = function(node: uiHost.Node, event: uiHost.Event, base: (uiHost.Node, uiHost.Event) -> ()): ()
      if event.kind == 'press' then
        node:emit 'onPress'
      elseif event.kind == 'release' then
        node:emit 'onRelease'
      elseif event.kind == 'cancel' then
        -- A cancelled press, such as one whose tracking was lost, lets the key go as a release would.
        node:emit 'onRelease'
        base(node, event)
      elseif event.kind ~= 'activate' then
        base(node, event)
      end
    end,
  })

  -- Legend props: text, held, size, the legend's size in metres before the text scale, and room, the width of the
  -- key's face in metres, which shrinks a legend that would not fit.
  host:registerVisual(owner, 'keyboard/legend', function(node: uiHost.Node, draw: uiHost.Draw): ()
    local colors = node.theme.colors
    draw:text { color = if node.props.held then colors.accentInk else colors.ink }
  end)
  local legend = host:registerKind(owner, {
    name = 'keyboard/legend',
    layout = {
      kind = 'text',
      text = function(props: uiHost.Props): string
        return props.text
      end,
      textStyle = function(props: uiHost.Props, theme: uiHost.Theme): lunette.LayoutTextStyle
        local letters = math.max(utf8.len(props.text) or #props.text, 1)
        local role = theme.type.label
        -- The legend size follows the text scale as the label role does.
        local wanted = props.size * role.size / LABEL_SIZE
        return {
          family = role.family,
          size = math.min(role.size, wanted, props.room * LEGEND_SPAN / (letters * LETTER_WIDTH)),
          weight = theme.type.label.weight,
          lineHeight = role.lineHeight,
          align = 'center',
          wrap = 'none',
        }
      end,
    },
    visuals = { 'keyboard/legend' },
  })
  return { Keys = area, Key = key, Legend = legend }
end

return kinds
