local schema = require '@lunette-plugin/schema'

local positive = schema.number { positive = true }
local hand = schema.enum<<'left' | 'right'>> { 'left', 'right' }
local expanded = schema.object {
  width = schema.default(positive)(0.32),
  height = schema.default(positive)(0.4),
}
local away = schema.object {
  scale = schema.default(positive)(1.25),
  width = schema.default(positive)(0.48),
  height = schema.default(positive)(0.6),
}
local angle = schema.number { minimum = 0, maximum = math.pi }
-- The menu fades as it turns away from the head, so it is not seen from behind or edge-on.
local facing = schema.refine(schema.object {
  -- Radians between the menu's face and the direction to the head within which it is fully opaque.
  visible = schema.default(angle)(1.25),
  -- Radians past which it is transparent and takes no input.
  hidden = schema.default(angle)(math.pi / 2),
})(function(value: { read visible: number, read hidden: number }): ()
  if value.hidden <= value.visible then
    error('hidden is not wider than visible', 0)
  end
end)
local descriptor = schema.object {
  hand = schema.default(hand) 'left',
  size = schema.default(positive)(0.115),
  offset = schema.default(schema.vector())(vector.pack(-0.03, -0.01, 0.125)),
  -- The list's content size on the wrist, and away from it, in metres at a scale of one. Away from the wrist the list
  -- has the same scale wherever it opens, so its size in view shows how far away it is.
  expanded = schema.default(expanded)(expanded.parse {}),
  away = schema.default(away)(away.parse {}),
  -- Ids of menu actions shown as buttons above the menu button, left to right. An action that is not registered
  -- shows no button. The host capture action's button shows the capture state.
  shortcuts = schema.default(schema.array(schema.string())) {
    'desktop/keyboard/toggle',
    'workspace-frame/recenter',
    'desktop/capture/toggle',
  },
  -- Saved by the menu: whether its list was open, and whether it was torn off the wrist, so a reload or a restart
  -- leaves it as it was. Placement memory keeps where a torn-off menu was left.
  open = schema.default(schema.boolean())(false),
  detached = schema.default(schema.boolean())(false),
  facing = schema.default(facing)(facing.parse {}),
}

export type Hand = schema.Output<typeof(hand)>
export type Config = schema.Input<typeof(descriptor)>
export type Settings = schema.Output<typeof(descriptor)>

return { schema = descriptor }
