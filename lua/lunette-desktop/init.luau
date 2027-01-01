-- The shipped desktop composes its plugin entries with configuration patches and starts them through the frame provider.

local plugin = require '@lunette-plugin'
local frame = require '@lunette-plugins/session/frame'
local workspaceFrame = require '@lunette-plugins/session/workspace-frame'
local savedSettings = require '@lunette-plugins/storage/saved-settings'
local surfaces = require '@lunette-plugins/interaction/surfaces'
local panels = require '@lunette-plugins/panels/service'
local drops = require '@lunette-plugins/interaction/drops'
local focus = require '@lunette-plugins/input/focus'
local bindings = require '@lunette-plugins/input/bindings'
local interaction = require '@lunette-plugins/interaction/pointers'
local laser = require '@lunette-plugins/input/laser'
local keyboard = require '@lunette-plugins/input/keyboard'
local uiHost = require '@lunette-plugins/ui/host'
local theme = require '@lunette-plugins/ui/theme'
local uiStandard = require '@lunette-plugins/ui/standard'
local notifications = require '@lunette-plugins/ui/notifications'
local accessibilityProvider = require '@lunette-plugins/ui/accessibility'
local accessibilitySettings = require '@lunette-plugins/ui/accessibility-settings'
local menu = require '@lunette-plugins/menu/action-registry'
local history = require '@lunette-plugins/session/history'
local selection = require '@lunette-plugins/manipulation/selection'
local tags = require '@lunette-plugins/workspace/tags'
local rules = require '@lunette-plugins/window/rule-resolver'
local placement = require '@lunette-plugins/window/placement'
local adoption = require '@lunette-plugins/window/adoption'
local windowCapture = require '@lunette-plugins/window/capture'
local windowSize = require '@lunette-plugins/window/size'
local layouts = require '@lunette-plugins/layout/catalog'
local arc = require '@lunette-plugins/layout/arc'
local errorStream = require '@lunette-plugins/diagnostics/error-stream'
local pacingProvider = require '@lunette-plugins/pacing/service'
local scaleProvider = require '@lunette-plugins/scale/service'
local audio = require '@lunette-plugins/audio/capture'
local audioAnalysis = require '@lunette-plugins/audio/analysis'
local render = require '@lunette-plugins/panels/renderer'
local backdrop = require '@lunette-plugins/environment/backdrop'
local monitors = require '@lunette-plugins/panels/monitors'
local decorations = require '@lunette-plugins/panels/decorations'
local pointing = require '@lunette-plugins/input/hand-pointers'
local mousePointer = require '@lunette-plugins/input/mouse-pointer'
local grab = require '@lunette-plugins/manipulation/grab'
local chords = require '@lunette-plugins/manipulation/chords'
local snapping = require '@lunette-plugins/manipulation/snapping'
local handles = require '@lunette-plugins/manipulation/handles'
local gizmo = require '@lunette-plugins/manipulation/gizmo'
local inspector = require '@lunette-plugins/manipulation/inspector'
local simulator = require '@lunette-plugins/input/simulator'
local input = require '@lunette-plugins/input/physical-routing'
local keyboardFocus = require '@lunette-plugins/input/keyboard-focus'
local keyboardDisplay = require '@lunette-plugins/input/keyboard-display'
local bindingsPanel = require '@lunette-plugins/input/bindings-panel'
local hostCapture = require '@lunette-plugins/input/host-capture'
local desktopEntries = require '@lunette-plugins/session/desktop-entries'
local launcher = require '@lunette-plugins/menu/launcher'
local wristMenu = require '@lunette-plugins/menu/wrist-menu'
local actions = require '@lunette-plugins/session/menu-actions'
local errors = require '@lunette-plugins/diagnostics/error-display'
local recovery = require '@lunette-plugins/diagnostics/recovery'
local workspaces = require '@lunette-plugins/workspace/service'
local workspaceMenu = require '@lunette-plugins/workspace/menu'
local workspaceGrid = require '@lunette-plugins/workspace/grid'
local workspaceSlide = require '@lunette-plugins/workspace/slide'
local workspaceCube = require '@lunette-plugins/workspace/cube'
local defaultRules = require '@lunette-plugins/window/configured-rules'
local arrangement = require '@lunette-plugins/layout/persistence'
local placementMemory = require '@lunette-plugins/layout/placement-memory'
local arrange = require '@lunette-plugins/layout/arrange'
local adoptionConsumer = require '@lunette-plugins/window/adoption-controller'
local pacing = require '@lunette-plugins/pacing/controller'
local scale = require '@lunette-plugins/scale/output-controller'
local manager = require '@lunette-plugins/session/plugin-manager'
local settings = require '@lunette-desktop/settings'
local management = require '@lunette-plugin/management'

local desktop = {}

type Options = {
  read patches: { plugin.Patch }?,
  read settings: settings.Config?,
}

local OPTION_KEYS: { string } = { 'patches', 'settings' }

-- Persistence, arrangement, and the history use factories to preserve state across activations. Rule sources precede adoption so they resolve the first window.
local DEFAULT: { plugin.Entry } = plugin.compose {
  { id = 'frame', definition = frame.definition },
  { id = 'workspace-frame', definition = workspaceFrame.definition },
  { id = 'theme', definition = theme.definition },
  { id = 'surfaces', definition = surfaces.definition },
  { id = 'panels', definition = panels.definition },
  { id = 'drops', definition = drops.definition },
  { id = 'focus', definition = focus.definition },
  { id = 'bindings', definition = bindings.definition },
  { id = 'interaction', definition = interaction.definition },
  { id = 'laser', definition = laser.definition },
  { id = 'ui-host', definition = uiHost.definition },
  { id = 'ui-standard', definition = uiStandard.definition },
  { id = 'keyboard', definition = keyboard.definition },
  { id = 'notifications', definition = notifications.definition },
  { id = 'accessibility', definition = accessibilityProvider.definition },
  { id = 'menu', definition = menu.definition },
  { id = 'history', definition = history.definition },
  { id = 'selection', definition = selection.definition },
  { id = 'tags', definition = tags.definition },
  { id = 'rules', definition = rules.definition },
  { id = 'placement', definition = placement.definition },
  { id = 'adoption', definition = adoption.definition },
  { id = 'layouts', definition = layouts.definition },
  { id = 'layout/arc', definition = arc.definition },
  { id = 'errors', definition = errorStream.definition },
  { id = 'pacing', definition = pacingProvider.definition },
  { id = 'scale', definition = scaleProvider.definition },
  { id = 'applications', definition = desktopEntries.definition },
  { id = 'audio', definition = audio.definition },
  { id = 'audio-analysis', definition = audioAnalysis.definition },
  { id = 'desktop/render', definition = render.definition },
  { id = 'desktop/decorations', definition = decorations.definition },
  { id = 'desktop/pointing', definition = pointing.definition },
  { id = 'desktop/mouse-pointer', definition = mousePointer.definition },
  { id = 'desktop/keyboard-focus', definition = keyboardFocus.definition },
  { id = 'desktop/grab', definition = grab.definition },
  { id = 'desktop/chords', definition = chords.definition },
  { id = 'desktop/snapping', definition = snapping.definition },
  { id = 'desktop/handles', definition = handles.definition },
  { id = 'desktop/gizmo', definition = gizmo.definition },
  { id = 'desktop/inspector', definition = inspector.definition },
  { id = 'desktop/simulator', definition = simulator.definition },
  { id = 'desktop/input', definition = input.definition },
  { id = 'desktop/keyboard', definition = keyboardDisplay.definition },
  { id = 'desktop/menu', definition = wristMenu.definition },
  { id = 'desktop/actions', definition = actions.definition },
  { id = 'desktop/capture', definition = hostCapture.definition },
  { id = 'desktop/bindings', definition = bindingsPanel.definition },
  { id = 'desktop/launcher', definition = launcher.definition },
  { id = 'desktop/errors', definition = errors.definition },
  { id = 'diagnostics/recovery', definition = recovery.definition },
  { id = 'desktop/rules', definition = defaultRules.definition },
  { id = 'desktop/persistence', definition = arrangement.definition },
  { id = 'desktop/workspaces', definition = workspaces.definition },
  { id = 'desktop/workspace-menu', definition = workspaceMenu.definition },
  { id = 'desktop/workspace-grid', definition = workspaceGrid.definition },
  { id = 'desktop/workspace-slide', definition = workspaceSlide.definition },
  { id = 'desktop/workspace-cube', definition = workspaceCube.definition },
  { id = 'desktop/monitors', definition = monitors.definition },
  { id = 'desktop/placement-memory', definition = placementMemory.definition },
  { id = 'desktop/arrange', definition = arrange.definition },
  { id = 'desktop/adoption', definition = adoptionConsumer.definition },
  { id = 'desktop/window-capture', definition = windowCapture.definition },
  { id = 'desktop/window-size', definition = windowSize.definition },
  { id = 'desktop/pacing', definition = pacing.definition },
  { id = 'desktop/scale', definition = scale.definition },
  { id = 'desktop/backdrop', definition = backdrop.definition },
  { id = 'desktop/manager', definition = manager.definition },
  { id = 'desktop/accessibility', definition = accessibilitySettings.definition },
}

-- Each setting becomes one configuration patch after the given ones, so one composition rejects a setting and a patch
-- naming one id.
local function patchesFor(options: Options): { plugin.Patch }?
  local given = options.settings
  local extra = options.patches
  if given == nil or (extra ~= nil and type(extra) ~= 'table') then
    return extra
  end
  settings.schema.parse(given, 'desktop settings')
  -- The given keys are copied unchanged so that composition still reports a malformed patch list by position.
  local patches: { [unknown]: unknown } = {}
  local last = 0
  for key, patch in (extra or {}) :: { [unknown]: unknown } do
    patches[key] = patch
    if type(key) == 'number' and key > last then
      last = key
    end
  end
  for id, config in given :: { [string]: unknown } do
    last += 1
    patches[last] = { id = id, config = config }
  end
  return (patches :: unknown) :: { plugin.Patch }
end

-- Returns the patched entries, which start in list order. Composition rejects unknown fields, duplicate ids, and two patches naming one id.
function desktop.compose(options: Options?): { plugin.Entry }
  if options == nil then
    return DEFAULT
  end
  plugin.rejectUnknownFields('desktop: the options', options, OPTION_KEYS, 0)
  return plugin.compose(DEFAULT, patchesFor(options))
end

-- Composition errors occur while the configuration loads, before LÖVR callbacks are bound.
function desktop.run(options: Options?): ()
  local entries = desktop.compose(options)
  local protected: { string } = {}
  for _, entry in entries do
    if
      entry.id == 'desktop/manager'
      or entry.id == 'desktop/menu'
      or entry.id == 'desktop/keyboard'
      or entry.id == 'desktop/pointing'
      or entry.id == 'desktop/actions'
      or entry.id == 'diagnostics/recovery'
    then
      protected[#protected + 1] = entry.id
    end
  end
  local running: management.Running? = nil
  frame.install {
    start = function(): ()
      if not running then
        -- The UI toolkit's providers can be reconfigured, because default appearance and the recovery plugin undo
        -- a configuration that breaks the interface. Other providers the protected entries need stay fixed.
        -- Settings changed in a session are saved in the save directory and apply over the configuration.
        running = management.start(entries, {
          protected = protected,
          reconfigurable = { 'ui-host', 'ui-standard' },
          saved = savedSettings.open 'settings.saved',
        })
      end
    end,
    stop = function(): ()
      local current = running
      running = nil
      if current then
        current.runtime:close()
      end
    end,
  }
end

return desktop
