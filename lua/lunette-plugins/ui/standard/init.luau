-- Registers the standard kinds, their visuals, and the theme's fonts, and publishes their constructors and the opening
-- of a panel's Settings popup.

local plugin = require '@lunette-plugin'
local lunette = require '@lunette'
local uiHost = require '@lunette-contracts/ui-host'
local uiComponents = require '@lunette-contracts/ui-components'
local menu = require '@lunette-contracts/menu'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local vocabulary = require '@lunette-contracts/vocabulary'
local structure = require '@self/private/structure'
local selectionControl = require '@self/private/selection-control'
local settings = require '@self/private/settings'
local bending = require '@self/private/bending'
local display = require '@self/private/display'
local actions = require '@self/private/actions'
local choices = require '@self/private/choices'
local values = require '@self/private/values'
local collections = require '@self/private/collections'
local overlays = require '@self/private/overlays'
local fields = require '@self/private/fields'
local scrollView = require '@self/private/scroll-view'
local markdown = require '@self/private/markdown'

local FONTS = {
  '@lunette-plugins/ui/standard/fonts/IBMPlexSans-Regular.ttf',
  '@lunette-plugins/ui/standard/fonts/IBMPlexSans-Medium.ttf',
  '@lunette-plugins/ui/standard/fonts/IBMPlexSans-SemiBold.ttf',
  '@lunette-plugins/ui/standard/fonts/Iosevka-Regular.ttf',
}

local function build(context: plugin.Context): uiComponents.Service
  local host = context:require(uiHost.capability)
  for _, file in FONTS do
    local data = lovr.filesystem.read(file)
    assert(type(data) == 'string', `ui: the font '{file}' could not be read`)
    lunette.loadLayoutFont(data)
  end
  -- A titled panel's menu control lists the panel actions of the menu provider while one runs.
  local connection = plugin.connectOptional(context, 'ui-standard/menu', menu.capability)
  local function menus(): menu.Service?
    local current = connection()
    return if current then current.service else nil
  end
  local openers = settings.openers()
  -- The Settings popup bends a panel through the interaction service's sessions while one runs.
  local bender = bending.new(plugin.connectOptional(context, 'ui-standard/interaction', interaction.capability))
  local published: { [string]: any } = {}
  local function add(registered: { [string]: uiHost.Constructor }): ()
    for name, constructor in registered do
      assert(published[name] == nil, `ui standard: {name} is registered twice`)
      published[name] = constructor
    end
  end
  add(display.register(host, context))
  add(structure.register(host, context, menus, openers, bender, selectionControl.connect(context)))
  for _, family in { actions, choices, values, collections, overlays, fields, markdown, scrollView } do
    add(family.register(host, context))
  end
  published.openSettings = function(_self: uiComponents.Service, surface: vocabulary.Surface): boolean
    if type(surface) ~= 'table' then
      error('ui standard: openSettings takes a surface, not a ' .. type(surface), 2)
    end
    return openers:open(surface)
  end
  published.closeSettings = function(_self: uiComponents.Service, surface: vocabulary.Surface): boolean
    if type(surface) ~= 'table' then
      error('ui standard: closeSettings takes a surface, not a ' .. type(surface), 2)
    end
    return openers:close(surface)
  end
  return table.freeze(published) :: any
end

return plugin.provider<<{}, {}, uiComponents.Service>> {
  name = 'ui-standard',
  capability = uiComponents.capability,
  requires = { uiHost.capability, frame.capability },
  build = function(context: plugin.Context): uiComponents.Service
    return build(context)
  end,
}
