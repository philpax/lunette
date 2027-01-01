-- Maps shipped entry ids to explicit definitions for test sessions without deriving module paths. A module loads when a
-- test names its entry, because most test files start no shipped plugin and an eager load of every module costs each
-- of them.
local compose = require '@lunette-plugin/compose'

local modules: { [string]: string } = {
  frame = '@lunette-plugins/session/frame',
  ['workspace-frame'] = '@lunette-plugins/session/workspace-frame',
  theme = '@lunette-plugins/ui/theme',
  surfaces = '@lunette-plugins/interaction/surfaces',
  panels = '@lunette-plugins/panels/service',
  drops = '@lunette-plugins/interaction/drops',
  focus = '@lunette-plugins/input/focus',
  bindings = '@lunette-plugins/input/bindings',
  interaction = '@lunette-plugins/interaction/pointers',
  laser = '@lunette-plugins/input/laser',
  keyboard = '@lunette-plugins/input/keyboard',
  ['ui-host'] = '@lunette-plugins/ui/host',
  ['ui-standard'] = '@lunette-plugins/ui/standard',
  notifications = '@lunette-plugins/ui/notifications',
  accessibility = '@lunette-plugins/ui/accessibility',
  ['desktop/accessibility'] = '@lunette-plugins/ui/accessibility-settings',
  menu = '@lunette-plugins/menu/action-registry',
  history = '@lunette-plugins/session/history',
  selection = '@lunette-plugins/manipulation/selection',
  tags = '@lunette-plugins/workspace/tags',
  rules = '@lunette-plugins/window/rule-resolver',
  placement = '@lunette-plugins/window/placement',
  adoption = '@lunette-plugins/window/adoption',
  layouts = '@lunette-plugins/layout/catalog',
  ['layout/arc'] = '@lunette-plugins/layout/arc',
  errors = '@lunette-plugins/diagnostics/error-stream',
  pacing = '@lunette-plugins/pacing/service',
  scale = '@lunette-plugins/scale/service',
  applications = '@lunette-plugins/session/desktop-entries',
  audio = '@lunette-plugins/audio/capture',
  ['audio-analysis'] = '@lunette-plugins/audio/analysis',
  ['desktop/render'] = '@lunette-plugins/panels/renderer',
  ['desktop/decorations'] = '@lunette-plugins/panels/decorations',
  ['desktop/pointing'] = '@lunette-plugins/input/hand-pointers',
  ['desktop/mouse-pointer'] = '@lunette-plugins/input/mouse-pointer',
  ['desktop/keyboard-focus'] = '@lunette-plugins/input/keyboard-focus',
  ['desktop/grab'] = '@lunette-plugins/manipulation/grab',
  ['desktop/chords'] = '@lunette-plugins/manipulation/chords',
  ['desktop/snapping'] = '@lunette-plugins/manipulation/snapping',
  ['desktop/handles'] = '@lunette-plugins/manipulation/handles',
  ['desktop/gizmo'] = '@lunette-plugins/manipulation/gizmo',
  ['desktop/inspector'] = '@lunette-plugins/manipulation/inspector',
  ['desktop/simulator'] = '@lunette-plugins/input/simulator',
  ['desktop/input'] = '@lunette-plugins/input/physical-routing',
  ['desktop/keyboard'] = '@lunette-plugins/input/keyboard-display',
  ['desktop/menu'] = '@lunette-plugins/menu/wrist-menu',
  ['desktop/actions'] = '@lunette-plugins/session/menu-actions',
  ['desktop/bindings'] = '@lunette-plugins/input/bindings-panel',
  ['desktop/launcher'] = '@lunette-plugins/menu/launcher',
  ['desktop/capture'] = '@lunette-plugins/input/host-capture',
  ['desktop/errors'] = '@lunette-plugins/diagnostics/error-display',
  ['diagnostics/recovery'] = '@lunette-plugins/diagnostics/recovery',
  ['desktop/workspaces'] = '@lunette-plugins/workspace/service',
  ['desktop/workspace-menu'] = '@lunette-plugins/workspace/menu',
  ['desktop/workspace-grid'] = '@lunette-plugins/workspace/grid',
  ['desktop/workspace-slide'] = '@lunette-plugins/workspace/slide',
  ['desktop/workspace-cube'] = '@lunette-plugins/workspace/cube',
  ['desktop/monitors'] = '@lunette-plugins/panels/monitors',
  ['desktop/rules'] = '@lunette-plugins/window/configured-rules',
  ['desktop/persistence'] = '@lunette-plugins/layout/persistence',
  ['desktop/arrange'] = '@lunette-plugins/layout/arrange',
  ['desktop/adoption'] = '@lunette-plugins/window/adoption-controller',
  ['desktop/pacing'] = '@lunette-plugins/pacing/controller',
  ['desktop/scale'] = '@lunette-plugins/scale/output-controller',
  ['desktop/backdrop'] = '@lunette-plugins/environment/backdrop',
  ['desktop/manager'] = '@lunette-plugins/session/plugin-manager',
}

local entries = setmetatable({} :: { [string]: compose.Source }, {
  __index = function(_: unknown, id: string): compose.Source?
    local path = modules[id]
    if path == nil then
      return nil
    end
    return (require(path) :: { definition: compose.Source }).definition
  end,
})

return table.freeze(entries)
